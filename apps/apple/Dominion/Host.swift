#if os(macOS)
import AppKit
import CoreImage.CIFilterBuiltins
import CryptoKit
import SwiftUI

// Runs the agent that ships inside the Mac app, and keeps what it needs: containers, Git, a key and projects
@Observable final class Host {
    static let shared = Host()

    private(set) var key = Keychain.read("anthropic") ?? ""
    private(set) var projects = (UserDefaults.standard.stringArray(forKey: "projects") ?? []).map { URL(filePath: $0) }
    private(set) var hasContainers = false
    private(set) var hasGit = false
    private(set) var tailscale: String?
    private(set) var process: Process?
    @ObservationIgnored private var input: FileHandle?

    static let environment = ProcessInfo.processInfo.environment
    private static let folder = URL.applicationSupportDirectory.appending(path: "Dominion")
    private static let log = folder.appending(path: "agent.log")
    static var code: String { (try? String(contentsOf: folder.appending(path: "code"), encoding: .utf8)) ?? "" }

    var ready: Bool { hasContainers && hasGit && !key.isEmpty && !projects.isEmpty }

    private init() {
        signal(SIGPIPE, SIG_IGN) // writing to an agent that just died must not end the app
        refresh()
    }

    // The installers work outside the app, so the screens that wait for them call this until it changes
    func refresh() {
        let files = FileManager.default
        hasContainers = Self.environment["DOMINION_CONTAINER"] != nil || files.isExecutableFile(atPath: "/usr/local/bin/container")
        // /usr/bin/git is always there, but without developer tools it only asks to install them
        hasGit = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git", "/var/db/xcode_select_link/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git"].contains(where: files.isExecutableFile)
        tailscale = tailscaleAddress()
    }

    // MARK: Setup

    struct Trouble: LocalizedError { let errorDescription: String? }

    // Apple's own package, checked against the release this app was tested with. Apple's installer does the rest.
    func installContainers() async throws {
        let (file, _) = try await URLSession.shared.download(from: URL(string: "https://github.com/apple/container/releases/download/1.8.0/container-1.8.0-installer-signed.pkg")!)
        let sum = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard sum == "bfa054108ad09e93d338d5a1c3e78eb36b7520893e38650aad47ffefa984fe45" else { throw Trouble(errorDescription: "The download was damaged. Try again.") }
        let package = FileManager.default.temporaryDirectory.appending(path: "Apple container.pkg")
        try? FileManager.default.removeItem(at: package)
        try FileManager.default.moveItem(at: file, to: package)
        NSWorkspace.shared.open(package)
    }
    func installGit() { _ = try? Process.run(URL(filePath: "/usr/bin/xcode-select"), arguments: ["--install"]) }

    func use(key: String) async throws {
        var request = URLRequest(url: URL(string: (Self.environment["ANTHROPIC_BASE_URL"] ?? "https://api.anthropic.com") + "/v1/models")!)
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        let status: Int?
        do { status = (try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode }
        catch { throw Trouble(errorDescription: "The key could not be checked. Is this Mac online?") }
        guard status == 200 else { throw Trouble(errorDescription: status == 401 ? "Anthropic did not accept that key." : "Anthropic could not check the key (status \(status ?? 0)).") }
        guard Keychain.write("anthropic", key) else { throw Trouble(errorDescription: "The key could not be saved in your keychain.") }
        self.key = key
        send()
    }

    func add(_ folders: [URL]) throws {
        var all = projects
        defer { set(all) }
        for folder in folders where !all.contains(folder) {
            let name = folder.lastPathComponent
            guard FileManager.default.fileExists(atPath: folder.appending(path: ".git").path) else { throw Trouble(errorDescription: "\(name) is not a Git repository.") }
            guard !all.contains(where: { $0.lastPathComponent == name }) else { throw Trouble(errorDescription: "There is already a project called \(name).") }
            all.append(folder)
        }
    }
    func remove(_ folder: URL) { set(projects.filter { $0 != folder }) }
    private func set(_ folders: [URL]) {
        projects = folders
        UserDefaults.standard.set(folders.map(\.path), forKey: "projects")
        send()
    }

    // MARK: The agent

    func start() async throws -> Remote {
        launch()
        for _ in 0..<60 {
            let remote = Remote(address: URL(string: "http://127.0.0.1:4242")!, code: Self.code)
            if (try? await remote.connect()) != nil { return remote }
            try await Task.sleep(for: .milliseconds(250))
        }
        let last = (try? String(contentsOf: Self.log, encoding: .utf8))?.split(separator: "\n").last.map(String.init)
        throw Trouble(errorDescription: last ?? "The agent did not start.")
    }

    private func launch() {
        guard process == nil else { return }
        let process = Process(), pipe = Pipe()
        process.executableURL = Bundle.main.url(forAuxiliaryExecutable: "dominion-agent")
        process.arguments = ["--app"]
        // An app opened from the Finder does not look in these folders
        process.environment = Self.environment.merging(["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]) { $1 }
        process.standardInput = pipe
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        FileManager.default.createFile(atPath: Self.log.path, contents: nil)
        if let log = try? FileHandle(forWritingTo: Self.log) { process.standardOutput = log; process.standardError = log }
        process.terminationHandler = { _ in
            Task { @MainActor in
                self.process = nil
                try? await Task.sleep(for: .seconds(2))
                self.launch()
            }
        }
        guard (try? process.run()) != nil else { return }
        self.process = process
        input = pipe.fileHandleForWriting // the agent quits when this closes, also if the app crashes
        send()
    }
    private func send() {
        guard process != nil, let line = try? JSONEncoder().encode(Setup(key: key, projects: projects.map(\.path))) else { return }
        try? input?.write(contentsOf: line + Data("\n".utf8))
    }
}

// Closing the window must not stop the agent, because a phone may be using it
final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

// Everything the agent needs. The login shows it once, and Settings shows it again.
struct Preparation: View {
    var start: (() -> Void)?
    @State private var host = Host.shared
    @State private var key = ""
    @State private var replacing = false
    @State private var busy: String?
    @State private var trouble: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if start != nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Set up this Mac").font(.face(.serif, 26))
                    Text("He works in orbs on this Mac. Each orb is a small Linux machine with its own copy of your code.").foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                step("Containers", host.hasContainers ? "Installed" : busy == "containers" ? "Downloading 170 MB…" : "Apple’s free tool that runs the orbs. Its installer asks for your Mac password.", done: host.hasContainers) {
                    if !host.hasContainers { Button("Install") { run("containers") { try await host.installContainers() } }.disabled(busy != nil) }
                }
                if !host.hasGit {
                    step("Git", "Apple’s command line tools include it. This opens Apple’s installer.", done: false) { Button("Install") { host.installGit() } }
                }
                step("Anthropic API key", keyDone ? "Saved in your keychain" : "He uses it to think. Anthropic bills you for what he uses.", done: keyDone) {
                    if keyDone { Button("Replace") { replacing = true } } else { Link("Get a key", destination: URL(string: "https://platform.claude.com/settings/keys")!).foregroundStyle(Color.copper) }
                } more: {
                    if !keyDone {
                        HStack {
                            SecureField("API key", text: $key, prompt: Text("sk-ant-…").foregroundStyle(Color.muted)).textFieldStyle(.plain).padding(.horizontal, 14).frame(height: 32).glassInput().onSubmit(saveKey)
                            Button(busy == "key" ? "Checking…" : "Save", action: saveKey).disabled(key.isEmpty || busy != nil)
                        }
                    }
                }
                step("Projects", host.projects.isEmpty ? "Choose the folders of your Git repositories. He works on copies." : "He works on copies of these.", done: !host.projects.isEmpty) {
                    Button("Add folder", action: choose)
                } more: {
                    ForEach(host.projects, id: \.self) { folder in
                        HStack {
                            Label { Text(folder.lastPathComponent) } icon: { Image(systemName: "folder").foregroundStyle(Color.muted) }.help(folder.path)
                            Spacer()
                            Button("Remove \(folder.lastPathComponent)", systemImage: "xmark") { host.remove(folder) }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.muted)
                        }
                    }
                }
            }
            .background(Color.card, in: .rect(cornerRadius: Metric.card))
            if let trouble { Label(trouble, systemImage: "exclamationmark.circle").foregroundStyle(Color.rose) }
            if let start {
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button { dismiss(); start() } label: { Text("Start").foregroundStyle(host.ready ? Color.ground : .muted).padding(.horizontal, 12) }.glass(primary: true).disabled(!host.ready).keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
            }
        }
        .font(.face(.sans, 14)).buttonBorderShape(.capsule)
        .padding(24).frame(width: 500).background(Color.ground)
        .task { while !Task.isCancelled { host.refresh(); try? await Task.sleep(for: .seconds(1)) } }
    }
    private var keyDone: Bool { !host.key.isEmpty && !replacing }

    private func step(_ name: String, _ detail: String, done: Bool, @ViewBuilder action: () -> some View, @ViewBuilder more: () -> some View = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle").font(.system(size: 17)).foregroundStyle(done ? Color.copper : .edge).accessibilityLabel(done ? "Ready" : "To do")
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.face(.sansMedium, 14))
                    Text(detail).font(.face(.sans, 13)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                action()
            }
            Group { more() }.padding(.leading, 29)
        }
        .padding(16).overlay(alignment: .bottom) { if name != "Projects" { Color.rule.frame(height: 1).padding(.leading, 45) } }
    }

    private func run(_ name: String, _ work: @escaping () async throws -> Void) {
        busy = name; trouble = nil
        Task {
            defer { busy = nil }
            do { try await work() } catch { trouble = (error as? Host.Trouble)?.errorDescription ?? "That did not work. Is this Mac online?" }
        }
    }
    private func saveKey() {
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty { return }
        run("key") { try await host.use(key: typed); key = ""; replacing = false }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true; panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        trouble = nil
        do { try host.add(panel.urls) } catch { trouble = (error as? Host.Trouble)?.errorDescription }
    }
}

// Scanning the code opens the iPhone app with the address and code filled in
struct Pairing: View {
    @State private var host = Host.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("Connect your iPhone").font(.face(.serif, 26))
            if let address = host.tailscale {
                qr("dominion://\(address):4242?code=\(Host.code)").interpolation(.none).resizable().frame(width: 200, height: 200).padding(14).background(.white, in: .rect(cornerRadius: Metric.card)).accessibilityLabel("Pairing code")
                Text("Point your iPhone’s camera at this. Tailscale must be on there too, signed in to the same account.").foregroundStyle(Color.muted)
                VStack(spacing: 6) { Text("\(address):4242"); Text(Host.code) }.font(.face(.mono, 14)).textSelection(.enabled)
                Text("Keep this Mac awake and Dominion open. Anyone with the code can use your agent.").font(.face(.sans, 13)).foregroundStyle(Color.muted)
            } else {
                Text("Your iPhone reaches this Mac through Tailscale, a free private network. Install it on both, sign in to the same account, and a code to scan appears here.").foregroundStyle(Color.muted)
                Link(destination: URL(string: "https://tailscale.com/download")!) { Text("Get Tailscale").foregroundStyle(Color.ground).padding(.horizontal, 12) }.glass(primary: true)
            }
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).glass()
        }
        .font(.face(.sans, 14)).multilineTextAlignment(.center).controlSize(.large).buttonBorderShape(.capsule)
        .padding(28).frame(width: 380).background(Color.ground)
        .task { while !Task.isCancelled { host.refresh(); try? await Task.sleep(for: .seconds(2)) } }
    }
    private func qr(_ text: String) -> Image {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage, let image = CIContext().createCGImage(output, from: output.extent) else { return Image(systemName: "qrcode") }
        return Image(decorative: image, scale: 1)
    }
}
#endif
