import AuthenticationServices
import CryptoKit
import SwiftUI

extension Account {
    var about: String {
        switch self {
        case .claude: "Runs the Claude Code on your Mac, on the plan you signed in to there"
        case .chatgpt: "Uses what your ChatGPT plan includes"
        case .anthropic, .openai: "\(company) bills you for what he uses"
        case .openrouter: "Claude, GPT and other models from one balance"
        }
    }
    func about(on place: Machine) -> String { self == .claude && place == .fly ? "Runs Claude Code on your Fly.io machine, on the plan you sign in to there" : about }
    var bills: String {
        switch self {
        case .claude: "Uses your Claude plan"
        case .chatgpt: "Uses your ChatGPT plan"
        case .anthropic, .openai: "\(company) bills you"
        case .openrouter: "From your OpenRouter balance"
        }
    }
    var page: URL {
        let page = switch self {
        case .claude: "https://code.claude.com/docs/en/setup"
        case .chatgpt: "https://chatgpt.com/settings/usage"
        case .anthropic: "https://platform.claude.com/settings/keys"
        case .openai: "https://platform.openai.com/api-keys"
        case .openrouter: "https://openrouter.ai/settings/keys"
        }
        return URL(string: page)!
    }
}

// Everything that is connected, as a checklist
struct Connections: View {
    let signOut: () -> Void
    @Environment(Service.self) private var service
    @Environment(\.dismiss) private var dismiss
    @State private var open: Account?
    @State private var spot: Machine?
    @State private var flying = false
    @State private var pairing = false

    private var fleet: Fleet? { service as? Fleet }
    private var machine: Service { service.machines.first { $0.kind == spot } ?? service.machines.first ?? service } // whose models are shown

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("Connections").font(.face(.serif, 28)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).glass().buttonBorderShape(.circle).controlSize(.large).keyboardShortcut(.cancelAction)
                }
                group("Machines", "Where he works.") {
                    let mac = service.machines.first { $0.kind == .mac }, fly = service.machines.first { $0.kind == .fly }
                    CheckRow(name: mac?.machine ?? "Your Mac", detail: mac?.offline == true ? "Not answering. Is it awake, with Dominion open?" : "Free. Works while it is awake with Dominion open", done: mac?.offline == false) {
                        if mac == nil { Button("Set up") { pairing = true }.accessibilityLabel("Set up your Mac") } else if mac?.isLocal == false { Button("Disconnect") { remove(.mac) } }
                    }
                    if fleet != nil {
                        CheckRow(name: "Fly.io", detail: fly == nil ? "Works while your Mac is off, in your own Fly.io account" : fly?.offline == true ? "Not answering" : fly?.cloud?.github == nil ? "Connect GitHub next, so he can get your code" : fly?.projects.isEmpty == true ? "Choose projects next" : "Fly.io bills you", done: fly?.offline == false && fly?.projects.isEmpty == false) {
                            Button(fly == nil ? "Set up" : "Change") { flying = true }.accessibilityLabel("\(fly == nil ? "Set up" : "Change") Fly.io")
                        }
                        .overlay(alignment: .top) { Color.rule.frame(height: 1) }
                    }
                }
                if service.machines.count > 1 {
                    Picker("Models on", selection: Binding { machine.kind } set: { spot = $0 }) { ForEach(service.machines, id: \.kind) { Text($0.machine).tag($0.kind) } }.pickerStyle(.segmented).labelsHidden().padding(.bottom, -10)
                }
                group("Models" + (service.machines.count > 1 ? " on \(machine.machine)" : ""), "What he thinks with. You bring these, and Dominion never charges for them.") {
                    ForEach(Account.allCases, id: \.self) { account in
                        let done = machine.accounts.contains(account)
                        CheckRow(name: account.name, detail: done ? account.bills : account.about(on: machine.kind), done: done) {
                            Button(done ? "Change" : "Set up") { open = account }.accessibilityLabel("\(done ? "Change" : "Set up") \(account.name)")
                        }
                        .overlay(alignment: .top) { if account != Account.allCases.first { Color.rule.frame(height: 1) } }
                    }
                }
            }
            .padding(20)
        }
        .buttonBorderShape(.capsule).background(Color.ground).frame(minWidth: Metric.touch ? nil : 460, minHeight: Metric.touch ? nil : 420)
        .sheet(item: $open) { account in
            AccountSheet(account: account, connected: machine.accounts.contains(account), host: machine.host, place: machine.kind, shell: machine.cloud?.shell, demo: service is Demo) { try await machine.connect(account, $0) }
        }
        .sheet(isPresented: $flying) {
            let fly = service.machines.first { $0.kind == .fly } as? Remote
            FlySheet(remote: fly, connected: { fleet?.add($0) }, disconnect: fly == nil ? nil : { remove(.fly) })
        }
        .sheet(isPresented: $pairing) { MacSheet { fleet?.add($0) } }
    }
    private func remove(_ kind: Machine) {
        if fleet?.remove(kind) != true { dismiss(); signOut() }
    }
    private func group(_ name: String, _ about: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.face(.sansMedium, 16))
            Text(about).font(.face(.sans, 14)).foregroundStyle(Color.muted)
            VStack(spacing: 0, content: rows).background(Color.card, in: .rect(cornerRadius: Metric.card)).padding(.top, 8)
        }
    }
}
extension Account: Identifiable { var id: Self { self } }
extension Machine { var symbol: String { self == .fly ? "cloud" : "desktopcomputer" } }

// Adds a Mac later, for someone who started on Fly.io
struct MacSheet: View {
    let connected: (Remote) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var code = ""
    @State private var busy = false
    @State private var trouble: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Your Mac").font(.face(.serif, 26))
            Text("Open Dominion on your Mac and press the phone button. Enter the address and code it shows. Tailscale must be on, here and there.").foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            input("Your Mac’s address", $address); input("Code", $code)
            Button(action: connect) { Text(busy ? "Connecting…" : "Connect").frame(maxWidth: .infinity).foregroundStyle(busy || address.isEmpty || code.isEmpty ? Color.muted : .ground) }.glass(primary: true).disabled(busy || address.isEmpty || code.isEmpty)
            if let trouble { Label(trouble, systemImage: "exclamationmark.circle").foregroundStyle(Color.rose).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
        }
        .font(.face(.sans, 15)).controlSize(.large).buttonBorderShape(.capsule).padding(24).padding(.top, Metric.touch ? 10 : 0).frame(width: Metric.touch ? nil : 380).background(Color.ground)
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
    private func input(_ name: String, _ text: Binding<String>) -> some View {
        TextField(name, text: text, prompt: Text(name).foregroundStyle(Color.muted)).textFieldStyle(.plain).autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never).keyboardType(.URL)
            #endif
            .padding(.horizontal, 20).frame(height: Metric.touch ? 50 : 38).glassInput()
    }
    private func connect() {
        busy = true; trouble = nil
        Task {
            defer { busy = false }
            do { connected(try await Remote.mac(address, code)); dismiss() } catch { trouble = error.localizedDescription }
        }
    }
}

// A step that is done or still to do
struct CheckRow<Actions: View>: View {
    let name: String, detail: String, done: Bool
    @ViewBuilder let action: Actions

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle").font(.system(size: Metric.touch ? 22 : 17)).foregroundStyle(done ? Color.copper : .edge).accessibilityLabel(done ? "Ready" : "To do")
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.face(.sansMedium, Metric.touch ? 16 : 14))
                Text(detail).font(.face(.sans, Metric.touch ? 14 : 13)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action.glass().fixedSize()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

// Connects one model account: with an approval page, with a pasted key, or by turning on the user's own Claude Code
struct AccountSheet: View {
    let account: Account, connected: Bool, host: String
    var place = Machine.mac // where the key is kept
    var shell: String? // where SSH reaches that machine
    var demo = false // nothing is really connected
    let save: (String?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var browser
    @State private var key = ""
    @State private var busy = false
    @State private var trouble: String?
    @State private var pasting = false
    @AppStorage("welcomedChatGPT") private var welcomed = false
    @State private var welcome = false

    var body: some View {
        Group { if welcome { greeting } else { form } }
            .font(.face(.sans, 15)).controlSize(.large).buttonBorderShape(.capsule).padding(24).padding(.top, Metric.touch ? 10 : 0)
            .frame(width: Metric.touch ? nil : 380).background(Color.ground)
            .presentationDetents(account == .claude && place == .fly ? [.large] : [.medium, .large]).presentationDragIndicator(.visible)
            #if os(macOS)
            .overlay(alignment: .topTrailing) { Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).glass().buttonBorderShape(.circle).keyboardShortcut(.cancelAction).padding(14) }
            #endif
    }
    // OpenAI asks apps to say this once, after the first sign-in
    private var greeting: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Image("ChatGPT").resizable().scaledToFit().frame(width: 44, height: 44).accessibilityHidden(true)
            Text("You’re using your ChatGPT plan").font(.face(.serif, 26))
            Text("When you choose ChatGPT plan for a thread, he uses what your plan includes. You can see and limit that in ChatGPT’s settings.").foregroundStyle(Color.muted)
            Link("Manage usage", destination: account.page).foregroundStyle(Color.ink)
            Spacer(minLength: 0)
            Button { dismiss() } label: { Text("Got it").foregroundStyle(Color.ground).frame(maxWidth: .infinity) }.glass(primary: true)
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: !Metric.touch).frame(maxWidth: .infinity)
    }
    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(account.name).font(.face(.serif, 26))
                Text("\(account.about(on: place)). Dominion adds no charge.").foregroundStyle(Color.muted)
                Text(account == .claude ? "Dominion never sees your Claude sign-in." : "The \(account.isPlan ? "sign-in" : "key") stays \(place == .mac ? "in your Mac’s keychain" : "on your own Fly.io machine"). Orbs never see it.").foregroundStyle(Color.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            if account == .claude, place == .fly {
                if !connected {
                    Guide(number: 1, title: "Open a shell there", detail: "Run this in Terminal on a computer, or in an SSH app on your phone. The first time, it shows a link to approve you on Fly.io.")
                    Command(text: "ssh \(shell ?? "dominion--default--your-org@sprites.dev")")
                    Guide(number: 2, title: "Sign in to Claude Code", detail: "Run this in that shell. Open the link it prints, sign in with Anthropic, and paste the code back into the shell.")
                    Command(text: "claude auth login")
                    Button { run { try await save("on") } } label: { wide(busy ? "Checking…" : "Use my Claude plan") }.glass(primary: true).disabled(busy)
                }
            } else if account == .claude {
                if !connected { Button { run { try await save("on") } } label: { wide(busy ? "Checking…" : "Use my Claude plan") }.glass(primary: true).disabled(busy) }
                Text("Sign in to Claude Code first: open Terminal on your Mac and run \(Text("claude auth login").font(.face(.mono, 14)).foregroundStyle(Color.ink))").foregroundStyle(Color.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Link(destination: account.page) { Text("Get Claude Code").frame(maxWidth: .infinity) }.foregroundStyle(Color.ink)
            } else if account == .chatgpt {
                Button { signIn(fresh: false) } label: { // OpenAI's own white button
                    HStack(spacing: 8) {
                        Image("ChatGPT").resizable().scaledToFit().frame(width: 21, height: 21)
                        Text(busy ? "Waiting for ChatGPT…" : "Continue with ChatGPT").font(.face(.sansMedium, 16))
                    }
                    .foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: Metric.touch ? 50 : 38).background(.white, in: .capsule).opacity(busy ? 0.6 : 1).contentShape(.capsule)
                }
                .buttonStyle(.plain).disabled(busy)
                if ChatGPTLogin.known != nil { Button { signIn(fresh: true) } label: { Text("Use another account").frame(maxWidth: .infinity) }.glass().disabled(busy) }
                Link(destination: account.page) { Text("Manage usage").frame(maxWidth: .infinity) }.foregroundStyle(Color.ink)
            } else if account == .openrouter && !pasting {
                Button { run { if demo { try await save("demo") } else { try await approve() } } } label: { wide(busy ? "Waiting for OpenRouter…" : "Continue to OpenRouter") }.glass(primary: true).disabled(busy)
                Button { pasting = true } label: { Text("Paste a key instead").frame(maxWidth: .infinity) }.glass().disabled(busy)
            } else {
                SecureField("API key", text: $key, prompt: Text(account == .anthropic ? "sk-ant-…" : account == .openai ? "sk-…" : "sk-or-…").foregroundStyle(Color.muted))
                    .textFieldStyle(.plain).padding(.horizontal, 20).frame(height: Metric.touch ? 50 : 38).glassInput().onSubmit(paste)
                Button(action: paste) { wide(busy ? "Checking…" : "Save key") }.glass(primary: true).disabled(key.isEmpty || busy)
                Link(destination: account.page) { Text("Get a key from \(account.company)").frame(maxWidth: .infinity) }.foregroundStyle(Color.ink)
            }
            if connected { Button { run { try await save(nil) } } label: { Text("Disconnect").foregroundStyle(Color.rose).frame(maxWidth: .infinity) }.glass().disabled(busy) }
            if let trouble { Label(trouble, systemImage: "exclamationmark.circle").foregroundStyle(Color.rose).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
        }
    }
    private func wide(_ text: String) -> some View { Text(text).frame(maxWidth: .infinity).foregroundStyle(busy || (key.isEmpty && ([.anthropic, .openai].contains(account) || pasting)) ? Color.muted : .ground) }

    private func paste() {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { run { try await save(key) } }
    }
    private func signIn(fresh: Bool) {
        run {
            try await save(demo ? "demo" : ChatGPTLogin(host: host).run(in: browser, fresh: fresh))
            if !welcomed { welcomed = true; welcome = true }
        }
    }
    private func run(_ work: @escaping () async throws -> Void) {
        busy = true; trouble = nil
        Task {
            do { try await work(); if !welcome { dismiss() } }
            catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {}
            catch { trouble = error.localizedDescription }
            busy = false
        }
    }

    // OpenRouter makes a key for Dominion once you approve it on their page. The code it returns is useless without the secret kept here.
    private func approve() async throws {
        func plain(_ data: Data) -> String { data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
        func random() -> String { plain(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }
        let secret = random(), state = random()
        var page = URLComponents(string: "https://openrouter.ai/auth")!
        page.queryItems = [
            .init(name: "callback_url", value: "dominion://openrouter"), .init(name: "code_challenge", value: plain(Data(SHA256.hash(data: Data(secret.utf8))))),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "key_label", value: "Dominion"), .init(name: "state", value: state),
        ]
        let back = try await browser.authenticate(using: page.url!, callback: .customScheme("dominion"), additionalHeaderFields: [:])
        let items = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let code = items.first(where: { $0.name == "code" })?.value, items.first(where: { $0.name == "state" })?.value == state else { throw Account.Rejected(errorDescription: "OpenRouter did not approve it.") }
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/auth/keys")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": code, "code_verifier": secret, "code_challenge_method": "S256"])
        struct Made: Decodable { let key: String }
        guard let made = try? JSONDecoder().decode(Made.self, from: await URLSession.shared.data(for: request).0) else { throw Account.Rejected(errorDescription: "OpenRouter did not return a key. Try again, or paste one.") }
        try await save(made.key)
    }
}

// OpenAI asks for this near the message box while a ChatGPT plan pays
struct PlanNote: View {
    var body: some View {
        HStack(spacing: 6) {
            Image("ChatGPT").resizable().scaledToFit().frame(width: 16, height: 16).accessibilityHidden(true)
            Text("Using ChatGPT plan")
            Spacer(minLength: 8)
            Link("Manage usage", destination: Account.chatgpt.page).foregroundStyle(Color.ink)
        }
        .font(.face(.sans, 13)).foregroundStyle(Color.muted).padding(.horizontal, 8)
    }
}

// The model, who pays for it and how hard he thinks. For use inside a menu.
struct ModelChoices: View {
    let choice: Choice, accounts: [Account], pick: (Choice) -> Void, connect: () -> Void

    var body: some View {
        let payers = Models.accounts(for: choice.model).filter(accounts.contains)
        Picker("Model", selection: part(\.model)) {
            ForEach(Models.names.filter { Models.accounts(for: $0).contains(where: accounts.contains) }, id: \.self, content: Text.init)
        }
        .pickerStyle(.inline).labelsHidden()
        if payers.count > 1 {
            // Toggles, because a menu hides the title of an inline picker
            Section("Pay with") { ForEach(payers, id: \.self) { payer in Toggle(payer.name, isOn: Binding { choice.account == payer } set: { _ in part(\.account).wrappedValue = payer }) } }
        }
        Picker(selection: part(\.effort)) { ForEach(Effort.allCases, id: \.self) { Text($0.name) } } label: { Text("Effort"); Text(choice.effort.name) }.pickerStyle(.menu)
        Divider()
        Button("Connections…", systemImage: "checklist", action: connect)
    }
    private func part<Value>(_ path: WritableKeyPath<Choice, Value>) -> Binding<Value> {
        Binding { choice[keyPath: path] } set: { value in
            var next = choice
            next[keyPath: path] = value
            pick(next.usable(with: accounts) ?? next)
        }
    }
}
