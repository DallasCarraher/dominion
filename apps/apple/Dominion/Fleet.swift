import SwiftUI

// Every machine that is connected, shown as one. Each thread stays on the machine it started on.
@Observable final class Fleet: Service {
    private(set) var remotes: [Remote]
    init(_ remotes: [Remote]) { self.remotes = remotes }

    override var machines: [Service] { remotes }
    override func home(of id: String?) -> Service { remotes.first { $0.thread(id) != nil } ?? self }

    override var projects: [String] {
        get { remotes.flatMap(\.projects).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
        set {}
    }
    override var threads: [AgentThread] { get { remotes.flatMap(\.threads) } set {} }
    override var accounts: [Account] { get { Account.allCases.filter { account in remotes.contains { $0.accounts.contains(account) } } } set {} }
    override var problem: Problem? { get { remotes.lazy.compactMap(\.problem).first } set { for remote in remotes { remote.problem = newValue } } }
    override var offline: Bool { get { remotes.allSatisfy(\.offline) } set {} }
    override var isLocal: Bool { remotes.contains(where: \.isLocal) }

    override func reply(_ id: String, _ draft: Draft) { on(id)?.reply(id, draft) }
    override func edit(_ id: String, _ edit: EditRequest) { on(id)?.edit(id, edit) }
    override func start(_ chore: Chore, in id: String, archive: Bool) { on(id)?.start(chore, in: id, archive: archive) }
    override func file(_ name: String, in id: String) async -> Data? { await on(id)?.file(name, in: id) }
    override func answer(_ id: String, _ action: Action) { on(id)?.answer(id, action) }
    override func stop(_ id: String) { on(id)?.stop(id) }
    override func close() { for remote in remotes { remote.close() } }
    private func on(_ id: String) -> Remote? { remotes.first { $0.thread(id) != nil } }

    func add(_ remote: Remote) {
        for old in remotes where old.kind == remote.kind { old.close() }
        remotes.removeAll { $0.kind == remote.kind }
        remotes.append(remote)
        if !remote.isLocal { Saved.write(remote) }
    }
    // Returns false when nothing is left
    func remove(_ kind: Machine) -> Bool {
        for old in remotes where old.kind == kind { old.close() }
        remotes.removeAll { $0.kind == kind }
        Saved.clear(kind)
        return !remotes.isEmpty
    }
}

// Puts Dominion on a Sprite in the user's own Fly.io account. The user's token is used here and then forgotten: the Sprite gets a
// narrower one, which reaches only the orbs it makes.
// https://docs.fly.io/sprites/sprites-2/scoped-tokens.md
struct FlySetup {
    let token: String
    private static let environment = ProcessInfo.processInfo.environment
    private static let server = environment["SPRITES_URL"] ?? "https://api.sprites.dev"
    private static let program = environment["DOMINION_AGENT_URL"] ?? "https://github.com/DallasCarraher/dominion/releases/download/agent-0.1.0/dominion-agent-linux-x86_64.gz"
    private static let sum = environment["DOMINION_AGENT_SUM"] ?? "89e1d2d453be9e937afa8e9daa88f0187aac2e04eee9bdb66ec88bdaba891a7b"
    private static let name = "dominion"

    struct Trouble: LocalizedError { let errorDescription: String? }

    func run(_ progress: (String) -> Void) async throws -> Remote {
        progress("Checking your token")
        _ = try await call("GET", "sprites")
        // Lasts a year. It cannot delete or read the Sprite it lives on, whose name has no dash.
        let inner = try await call("POST", "tokens", ["description": "Dominion", "ttl": 31_536_000, "name_prefix": "dominion-", "sprites": ["*": ["read", "create", "start", "stop", "destroy", "exec", "fs"]]])
        guard let inner = inner["token"] as? String else { throw Trouble(errorDescription: "Fly.io did not make a token for Dominion.") }

        progress("Creating a Sprite for Dominion")
        do { _ = try await call("POST", "sprites", ["name": Self.name, "config": ["max_cpus": 2, "max_ram_gb": 4]]) } // Claude Code asks for 4 GB. Fly.io bills what is used.
        catch let refused as Refused where refused.status == 409 {} // it is already there, so this repairs or updates it

        guard let place = try await call("GET", "sprites/\(Self.name)")["organization"] as? String else { throw Trouble(errorDescription: "Fly.io did not say which organization the Sprite is in.") }

        progress("Installing Dominion there")
        try await shell(#"""
            set -e; umask 077; mkdir -p ~/dominion; cd ~/dominion
            ldconfig -p | grep -q 'libcurl.so.4 ' && command -v git >/dev/null || { sudo apt-get update -qq; sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git libcurl4t64 ca-certificates; } >&2
            curl -fsSL "$PROGRAM" -o agent.gz; echo "$SUM  agent.gz" | sha256sum -c - >&2; gunzip -f agent.gz; chmod 700 agent
            printf %s "$TOKEN" > sprites
            printf %s "$SHELL_AT" > shell
            printf '%s\n' '#!/bin/bash' 'cd "$(dirname "$0")"' 'export SPRITES_TOKEN=$(cat sprites) DOMINION_SHELL=$(cat shell) DOMINION_CLAUDE=~/.local/bin/claude' 'exec ./agent --cloud' > start; chmod 700 start
            # For a Claude plan: the newest Claude Code, from Anthropic. Everything else works without it.
            curl -fsSL "$CLAUDE" | bash >&2 || true
            """#, ["PROGRAM": Self.program, "SUM": Self.sum, "TOKEN": inner, "CLAUDE": "https://claude.ai/install.sh", "SHELL_AT": "\(Self.name)--default--\(place)@sprites.dev"])

        progress("Starting him")
        let folder = try await shell(#"cd ~/dominion && pwd"#).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await call("PUT", "sprites/\(Self.name)/services/http", ["endpoint": ["port": 8080, "protocol": "http"], "restart": "always", "process": ["argv": [folder + "/start"]]])
        _ = try? await call("POST", "sprites/\(Self.name)/services/http/restart")
        // Open to the internet, because Fly.io's own sign-in is for browsers. The agent answers only to its code.
        _ = try await call("PUT", "sprites/\(Self.name)", ["url_settings": ["auth": "public"]])
        guard let url = try await call("GET", "sprites/\(Self.name)")["url"] as? String, let address = URL(string: url) else { throw Trouble(errorDescription: "Fly.io gave no address for the Sprite.") }
        let code = try await shell(#"for _ in $(seq 100); do cat ~/.local/share/Dominion/code 2>/dev/null && exit; sleep 0.2; done; exit 1"#).trimmingCharacters(in: .whitespacesAndNewlines)

        let remote = Remote(address: address, code: code, kind: .fly)
        for attempt in 1... {
            do { try await remote.connect(); break } catch { if attempt == 10 { throw Trouble(errorDescription: "Dominion was installed but does not answer yet. Try again in a minute.") }; try await Task.sleep(for: .seconds(2)) }
        }
        return remote
    }

    private struct Refused: LocalizedError { let status: Int, errorDescription: String? }

    @discardableResult private func shell(_ script: String, _ environment: [String: String] = [:]) async throws -> String {
        let result = try await call("POST", "sprites/\(Self.name)/exec", ["argv": ["bash", "-c", script], "env": environment, "timeout_ms": 600_000, "stream": false])
        guard result["exit_status"] as? Int == 0 else { throw Trouble(errorDescription: "Dominion could not be installed. \((result["stderr"] as? String ?? "").split(separator: "\n").suffix(2).joined(separator: " "))") }
        return result["stdout"] as? String ?? ""
    }
    // The last line is the answer. An error can come there too, after status 200.
    @discardableResult private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: Self.server + "/v1/" + path)!)
        request.httpMethod = method; request.timeoutInterval = 620
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("2026-12-01", forHTTPHeaderField: "Sprites-Api-Version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) } catch { throw Trouble(errorDescription: "Fly.io cannot be reached. Are you online?") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0, line = data.split(separator: 10).last ?? Data()
        let answer = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:]
        if status < 300, answer["type"] as? String != "error" { return answer }
        let detail = answer["error"] as? [String: Any], words = detail?["message"] as? String ?? answer["error"] as? String ?? answer["message"] as? String ?? "Status \(status)"
        let advice = switch status {
        case 401: "Fly.io did not accept that token."
        case 402: "Your Fly.io account needs a payment method or credit. \(words)"
        case 403 where path == "tokens": "That token may not make others. Create one in the Fly.io dashboard without an expiry."
        default: words
        }
        throw Refused(status: status, errorDescription: advice)
    }
}

// Sets up Fly.io, then GitHub, then the projects. Each step shows only once the one before it is done.
struct FlySheet: View {
    var remote: Remote?
    let connected: (Remote) -> Void, disconnect: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var github = ""
    @State private var step: String?
    @State private var trouble: String?
    @State private var repositories: [String]?
    @State private var search = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Fly.io").font(.face(.serif, 26)).accessibilityAddTraits(.isHeader)
                        Text("He works on machines in your own Fly.io account, also while your Mac is off. Fly.io bills you, and Dominion adds no charge.").foregroundStyle(Color.muted)
                    }
                    Spacer(minLength: 8)
                    if remote?.projects.isEmpty == false { Button { dismiss() } label: { Text("Done").foregroundStyle(Color.ground) }.glass(primary: true).disabled(step != nil).keyboardShortcut(.cancelAction) }
                    else { Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).glass().buttonBorderShape(.circle).disabled(step != nil).keyboardShortcut(.cancelAction) }
                }
                if let remote {
                    if let login = remote.cloud?.github { projects(remote, login) } else { connectGitHub(remote) }
                    if let disconnect { Button { disconnect(); dismiss() } label: { Text("Disconnect Fly.io").foregroundStyle(Color.rose).frame(maxWidth: .infinity) }.glass().disabled(step != nil)
                        Text("This forgets it on this device. To stop paying for storage, delete the Sprites called dominion in your Fly.io dashboard.").font(.face(.sans, 13)).foregroundStyle(Color.muted)
                    }
                } else { connectFly }
                if let trouble { Label(trouble, systemImage: "exclamationmark.circle").foregroundStyle(Color.rose) }
            }
            .fixedSize(horizontal: false, vertical: true).padding(24)
        }
        .font(.face(.sans, 15)).controlSize(.large).buttonBorderShape(.capsule)
        .frame(width: Metric.touch ? nil : 440, height: Metric.touch ? nil : 520).background(Color.ground)
        .presentationDetents([.large]).presentationDragIndicator(.visible).interactiveDismissDisabled(step != nil)
    }

    @ViewBuilder private var connectFly: some View {
        Guide(number: 1, title: "Create a token", detail: "In your Fly.io dashboard, open Sprites, then Tokens, and create one without an expiry.")
        Link(destination: URL(string: "https://fly.io/dashboard/personal/sprites/tokens")!) { Text("Open Fly.io").frame(maxWidth: .infinity) }.glass()
        Guide(number: 2, title: "Paste it here", detail: "It is used once to set up Dominion, and is not kept.")
        secret("Fly.io token", $token, "fm2_…") { setUp() }
        primary(step ?? "Set up on Fly.io", token) { setUp() }
        Text("He takes one small machine for himself and one for each thread. They sleep when he is not working. Fly.io’s Free plan allows 3 in all.").font(.face(.sans, 13)).foregroundStyle(Color.muted)
    }
    @ViewBuilder private func connectGitHub(_ remote: Remote) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Connect GitHub").font(.face(.sansMedium, 17))
            Text("Away from your Mac, he gets your code from GitHub and ships to it. Create a token for the repositories he may use, with Contents set to read and write.").foregroundStyle(Color.muted)
        }
        Link(destination: URL(string: "https://github.com/settings/personal-access-tokens/new?name=Dominion&contents=write")!) { Text("Create a token on GitHub").frame(maxWidth: .infinity) }.glass()
        secret("GitHub token", $github, "github_pat_…") { save(remote) }
        primary(step ?? "Connect GitHub", github) { save(remote) }
        Text("It stays on your own Fly.io machine. Orbs never see it.").font(.face(.sans, 13)).foregroundStyle(Color.muted)
    }
    @ViewBuilder private func projects(_ remote: Remote, _ login: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Projects").font(.face(.sansMedium, 17))
            Text("Choose what he may work on. Signed in to GitHub as \(login).").foregroundStyle(Color.muted)
        }
        if let repositories {
            if repositories.count > 8 {
                TextField("Search", text: $search, prompt: Text("Search").foregroundStyle(Color.muted)).textFieldStyle(.plain).autocorrectionDisabled().padding(.horizontal, 20).frame(height: Metric.touch ? 46 : 36).glassInput()
            }
            let shown = repositories.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
            VStack(spacing: 0) {
                ForEach(shown, id: \.self) { repository in
                    let name = repository.split(separator: "/").last.map(String.init) ?? repository, added = remote.projects.contains(name)
                    Button { act(added ? "Removing \(name)" : "Copying \(name)") { try await remote.change(repository, add: !added) } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: added ? "checkmark.circle.fill" : "circle").font(.system(size: Metric.touch ? 22 : 17)).foregroundStyle(added ? Color.copper : .edge)
                            Text(repository).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12).contentShape(.rect)
                    }
                    .buttonStyle(.plain).disabled(step != nil).accessibilityLabel(repository).accessibilityValue(added ? "Added" : "Not added")
                    .overlay(alignment: .top) { if repository != shown.first { Color.rule.frame(height: 1) } }
                }
            }
            .background(Color.card, in: .rect(cornerRadius: Metric.card))
            if repositories.isEmpty { Text("This token reaches no repositories.").foregroundStyle(Color.muted) }
        }
        if let step { HStack(spacing: 10) { ProgressView().controlSize(.small); Text(step + "…").foregroundStyle(Color.muted) } }
        else if repositories == nil { Button { load(remote) } label: { Text("Try again").frame(maxWidth: .infinity) }.glass() }
        Button { act("Disconnecting GitHub") { try await remote.connect(github: nil) } } label: { Text("Disconnect GitHub").frame(maxWidth: .infinity) }.glass().disabled(step != nil)
            .task(id: step == nil) { if repositories == nil, trouble == nil { load(remote) } } // waits for the token check to end
    }

    private func secret(_ name: String, _ text: Binding<String>, _ example: String, _ done: @escaping () -> Void) -> some View {
        SecureField(name, text: text, prompt: Text(example).foregroundStyle(Color.muted)).textFieldStyle(.plain).padding(.horizontal, 20).frame(height: Metric.touch ? 50 : 38).glassInput().onSubmit(done).disabled(step != nil)
    }
    private func primary(_ title: String, _ text: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) { if step != nil { ProgressView().controlSize(.small) }; Text(step == nil ? title : title + "…") }.frame(maxWidth: .infinity).foregroundStyle(step != nil || text.isEmpty ? Color.muted : .ground)
        }
        .glass(primary: true).disabled(step != nil || text.isEmpty)
    }

    private func setUp() {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty { act("Checking your token") { connected(try await FlySetup(token: token).run { step = $0 }); self.token = "" } }
    }
    private func save(_ remote: Remote) {
        let token = github.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty { act("Checking your token") { repositories = nil; try await remote.connect(github: token); github = "" } }
    }
    private func load(_ remote: Remote) { act("Asking GitHub") { repositories = try await remote.repositories() } }
    private func act(_ name: String, _ work: @escaping () async throws -> Void) {
        if step != nil { return }
        step = name; trouble = nil
        Task {
            defer { step = nil }
            do { try await work() } catch { trouble = error.localizedDescription }
        }
    }
}

// One numbered step to do somewhere else
struct Guide: View {
    let number: Int, title: String, detail: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)").font(.face(.sansBold, 14)).frame(width: 26, height: 26).background(Color.raised, in: .circle)
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.face(.sansMedium, 16)); Text(detail).foregroundStyle(Color.muted) }
        }
    }
}

// A command to run somewhere else. Press it to copy.
struct Command: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            #if os(iOS)
            UIPasteboard.general.string = text
            #else
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            #endif
            copied = true
            Task { try? await Task.sleep(for: .seconds(2)); copied = false }
        } label: {
            HStack(spacing: 10) {
                Text(text).font(.face(.mono, 13)).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: copied ? "checkmark" : "doc.on.doc").foregroundStyle(Color.muted)
            }
            .padding(.horizontal, 16).padding(.vertical, 12).background(Color.card, in: .rect(cornerRadius: Metric.card)).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel("Copy \(text)").accessibilityValue(copied ? "Copied" : "")
    }
}
