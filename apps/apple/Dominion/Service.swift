import Security
import SwiftUI

enum Machine: String { case mac, fly }

// What the screens read and call. Demo scripts it, Remote talks to the agent on one machine, and Fleet holds every Remote.
@Observable class Service {
    var projects: [String] = []
    var threads: [AgentThread] = []
    var accounts: [Account] = [] // the connected ones
    var host = "" // what OpenAI calls the machine he works on
    var problem: Problem?
    var offline = false

    struct Problem { let text: String, retry: (() -> Void)? }

    var cloud: Cloud? // what the agent says about itself when it runs away from a Mac
    var kind: Machine { .mac }
    var isLocal: Bool { false } // the agent runs on this machine
    var machine: String { kind == .fly ? "Fly.io" : isLocal ? "This Mac" : "Your Mac" }
    var machines: [Service] { [self] }
    func home(of id: String?) -> Service { self } // the machine a thread runs on

    func create(_ project: String, _ draft: Draft, _ choice: Choice) -> String { "" }
    func reply(_ id: String, _ draft: Draft) {}
    func edit(_ id: String, _ edit: EditRequest) {}
    func start(_ chore: Chore, in id: String, archive: Bool = false) {}
    func connect(_ account: Account, _ key: String?) async throws {}
    func file(_ name: String, in id: String) async -> Data? { nil }
    func answer(_ id: String, _ action: Action) {}
    func stop(_ id: String) {}
    func close() {}

    func thread(_ id: String?) -> AgentThread? { threads.first { $0.id == id } }
    var active: [AgentThread] { threads.filter { $0.archived != true } }
    var ordered: [AgentThread] { projects.flatMap { project in active.filter { $0.project == project } } }
    var waiting: [AgentThread] { ordered.filter(\.needsYou) }
    func nextWaiting(after id: String?) -> String? {
        let all = ordered, start = (all.firstIndex { $0.id == id } ?? -1) + 1
        return (all[start...] + all[..<start]).first(where: \.needsYou)?.id
    }
}

@Observable final class Remote: Service {
    struct Refused: LocalizedError { let errorDescription: String? }
    let address: URL, code: String
    private let place: Machine
    @ObservationIgnored private var feed: Task<Void, Never>?
    @ObservationIgnored private var heard = false

    init(address: URL, code: String, kind: Machine = .mac) { self.address = address; self.code = code; place = kind }
    override var kind: Machine { place }
    override var isLocal: Bool { place == .mac && address.host() == "127.0.0.1" }
    private var spoken: String { place == .fly ? "Fly.io" : "your Mac" }

    static func url(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.contains("://") ? text : "http://" + text), url.host() != nil else { return nil }
        return url
    }

    static func mac(_ address: String, _ code: String) async throws -> Remote {
        guard let url = url(address), !code.isEmpty else { throw Refused(errorDescription: "Enter the address and code your Mac shows.") }
        let remote = Remote(address: url, code: code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        do { try await remote.connect() }
        catch let refused as Refused { throw refused }
        catch { throw Refused(errorDescription: "No answer from \(address). Check that Dominion is open on your Mac, and that Tailscale is on.") }
        return remote
    }

    // Returns once the threads have arrived, then keeps listening
    func connect() async throws {
        var events = try await open().makeAsyncIterator()
        while !heard {
            guard let line = try await events.next() else { throw Refused(errorDescription: "The agent closed the connection.") }
            take(line)
        }
        offline = false
        feed?.cancel()
        feed = Task { [weak self] in
            do { while let line = try await events.next() { self?.take(line) } } catch {}
            await self?.listen()
        }
    }
    // Keeps trying, for a machine that does not answer now
    func follow() { feed?.cancel(); offline = true; feed = Task { [weak self] in await self?.listen() } }
    private func listen() async {
        while !Task.isCancelled {
            offline = true
            try? await Task.sleep(for: .seconds(1))
            do {
                let lines = try await open()
                offline = false
                for try await line in lines { take(line) }
            } catch {}
        }
    }
    override func close() { feed?.cancel() }

    override func create(_ project: String, _ draft: Draft, _ choice: Choice) -> String {
        let id = UUID().uuidString.lowercased()
        // Shown at once. The agent's own copy replaces it a moment later.
        threads.insert(AgentThread(id: id, title: draft.title, project: project, branch: "", status: .waking, activity: "Starting the orb", choice: choice, log: draft.entries), at: 0)
        post("threads", NewThreadRequest(id: id, project: project, text: draft.text, model: choice.model, account: choice.account, effort: choice.effort, files: draft.files))
        return id
    }
    override func reply(_ id: String, _ draft: Draft) { post("threads/\(id)/replies", ReplyRequest(text: draft.text, files: draft.files)) }
    override func edit(_ id: String, _ edit: EditRequest) { post("threads/\(id)/edits", edit) }
    override func start(_ chore: Chore, in id: String, archive: Bool) { post("threads/\(id)/chores", ChoreRequest(chore: chore, archive: archive)) }
    override func connect(_ account: Account, _ key: String?) async throws {
        do { try await deliver(body("accounts", AccountRequest(account: account, key: key))) }
        catch let refused as Refused { throw refused }
        catch { throw Refused(errorDescription: "That did not reach \(spoken).") }
    }
    func connect(github token: String?) async throws { try await deliver(body("github", GitHubRequest(token: token))) }
    func change(_ repository: String, add: Bool) async throws {
        var request = body("projects", ProjectRequest(repository: repository, add: add))
        request.timeoutInterval = 600 // a big project takes a while to copy
        try await deliver(request)
    }
    func repositories() async throws -> [String] {
        let (data, response) = try await URLSession.shared.data(for: request("repositories"))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw refusal(data) }
        return try JSONDecoder().decode([String].self, from: data)
    }
    override func file(_ name: String, in id: String) async -> Data? {
        guard let (data, response) = try? await URLSession.shared.data(for: request("threads/\(id)/files/\(name)")), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
    override func answer(_ id: String, _ action: Action) { post("threads/\(id)/answers", AnswerRequest(action: action.id)) }
    override func stop(_ id: String) { post("threads/\(id)/stop", AnswerRequest(action: "stop")) }

    private func request(_ path: String) -> URLRequest {
        var request = URLRequest(url: address.appending(path: path))
        request.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 40 // the agent sends something every 15 seconds
        return request
    }
    private func open() async throws -> AsyncLineSequence<URLSession.AsyncBytes> {
        let (bytes, response) = try await URLSession.shared.bytes(for: request("events"))
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return bytes.lines
        case 401: throw Refused(errorDescription: "That code is not right.")
        default: throw Refused(errorDescription: "Something else is running at that address.")
        }
    }
    private func post(_ path: String, _ content: some Encodable) { send(body(path, content)) }
    private func body(_ path: String, _ content: some Encodable) -> URLRequest {
        var request = request(path)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(content)
        return request
    }
    private func send(_ request: URLRequest) {
        problem = nil
        Task {
            do { try await deliver(request) }
            catch let refused as Refused { problem = Problem(text: refused.localizedDescription, retry: nil) }
            catch { problem = Problem(text: "That did not reach \(spoken).") { [weak self] in self?.send(request) } }
        }
    }
    private func deliver(_ request: URLRequest) async throws {
        let (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 202 { return }
        throw refusal(data)
    }
    private func refusal(_ data: Data) -> Refused {
        struct Reply: Decodable { struct Detail: Decodable { let message: String }; let error: Detail }
        return Refused(errorDescription: (try? JSONDecoder().decode(Reply.self, from: data).error.message) ?? "The agent did not accept that. Is Dominion up to date on \(spoken)?")
    }
    private func take(_ line: String) {
        guard line.hasPrefix("data:"), let event = try? JSONDecoder().decode(Event.self, from: Data(line.dropFirst(5).utf8)) else { return }
        switch event {
        case .all(let all): projects = all.projects; threads = all.threads; accounts = all.accounts ?? [.anthropic]; host = all.host ?? ""; cloud = all.cloud; heard = true
        case .thread(let thread):
            withAnimation(.message) {
                if let i = threads.firstIndex(where: { $0.id == thread.id }) { threads[i] = thread } else { threads.insert(thread, at: 0) }
            }
        case .entry(let id, let entry): // streamed text grows in place, without an animation per word
            guard let i = threads.firstIndex(where: { $0.id == id }) else { return }
            if let j = threads[i].log.lastIndex(where: { $0.id == entry.id }) { threads[i].log[j] = entry } else { withAnimation(.message) { threads[i].log.append(entry) } }
        }
    }
}

// The address and code to reconnect with, for each machine
enum Saved {
    private static func name(_ kind: Machine) -> String { kind == .mac ? "agent" : kind.rawValue }
    static func read(_ kind: Machine) -> Remote? {
        let parts = Keychain.read(name(kind))?.split(separator: "\n").map(String.init) ?? []
        return parts.count == 2 ? Remote.url(parts[0]).map { Remote(address: $0, code: parts[1], kind: kind) } : nil
    }
    static func write(_ remote: Remote) { Keychain.write(name(remote.kind), "\(remote.address.absoluteString)\n\(remote.code)") }
    static func clear(_ kind: Machine) { Keychain.clear(name(kind)) }
}

enum Keychain {
    private static func item(_ name: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.dallascarraher.agent", kSecAttrAccount: name] }

    static func read(_ name: String) -> String? {
        var found: CFTypeRef?
        guard SecItemCopyMatching(item(name).merging([kSecReturnData: true]) { $1 } as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    @discardableResult static func write(_ name: String, _ value: String) -> Bool {
        clear(name)
        return SecItemAdd(item(name).merging([kSecValueData: Data(value.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil) == errSecSuccess
    }
    static func clear(_ name: String) { SecItemDelete(item(name) as CFDictionary) }
}
