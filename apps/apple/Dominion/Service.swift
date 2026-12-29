import Security
import SwiftUI

// What the screens read and call. Demo scripts it, and Remote talks to the agent on a Mac.
@Observable class Service {
    var projects: [String] = []
    var threads: [AgentThread] = []
    var problem: Problem?
    var offline = false

    struct Problem { let text: String, retry: (() -> Void)? }

    func create(_ project: String, _ text: String, _ model: String) -> String { "" }
    func reply(_ id: String, _ text: String, _ model: String) {}
    func answer(_ id: String, _ action: Action) {}
    func stop(_ id: String) {}
    func close() {}

    func thread(_ id: String?) -> AgentThread? { threads.first { $0.id == id } }
    var ordered: [AgentThread] { projects.flatMap { project in threads.filter { $0.project == project } } }
    var waiting: [AgentThread] { ordered.filter(\.needsYou) }
    func nextWaiting(after id: String?) -> String? {
        let all = ordered, start = (all.firstIndex { $0.id == id } ?? -1) + 1
        return (all[start...] + all[..<start]).first(where: \.needsYou)?.id
    }
}

@Observable final class Remote: Service {
    struct Refused: LocalizedError { let errorDescription: String? }
    private let address: URL
    private let code: String
    @ObservationIgnored private var feed: Task<Void, Never>?

    init(address: URL, code: String) { self.address = address; self.code = code }

    static func url(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.contains("://") ? text : "http://" + text), url.host() != nil else { return nil }
        return url
    }

    // Returns once the threads have arrived, then keeps listening
    func connect() async throws {
        var events = try await open().makeAsyncIterator()
        while threads.isEmpty && projects.isEmpty {
            guard let line = try await events.next() else { throw Refused(errorDescription: "The agent closed the connection.") }
            take(line)
        }
        feed = Task { [weak self] in
            do { while let line = try await events.next() { self?.take(line) } } catch {}
            while !Task.isCancelled {
                self?.offline = true
                try? await Task.sleep(for: .seconds(1))
                do {
                    guard let lines = try await self?.open() else { return }
                    self?.offline = false
                    for try await line in lines { self?.take(line) }
                } catch {}
            }
        }
    }
    override func close() { feed?.cancel() }

    override func create(_ project: String, _ text: String, _ model: String) -> String {
        let id = UUID().uuidString.lowercased()
        // Shown at once. The agent's own copy replaces it a moment later.
        threads.insert(AgentThread(id: id, title: AgentThread.title(text), project: project, branch: "", status: .waking, activity: "Starting the orb", log: [Entry(.user(text))]), at: 0)
        post("threads", NewThreadRequest(id: id, project: project, text: text, model: Models.id(model)))
        return id
    }
    override func reply(_ id: String, _ text: String, _ model: String) { post("threads/\(id)/replies", ReplyRequest(text: text, model: Models.id(model))) }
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
    private func post(_ path: String, _ body: some Encodable) {
        var request = request(path)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)
        send(request)
    }
    private func send(_ request: URLRequest) {
        problem = nil
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if (response as? HTTPURLResponse)?.statusCode == 202 { return }
                struct Reply: Decodable { struct Detail: Decodable { let message: String }; let error: Detail }
                problem = Problem(text: (try? JSONDecoder().decode(Reply.self, from: data).error.message) ?? "The agent did not accept that.", retry: nil)
            } catch { problem = Problem(text: "That did not reach your Mac.") { [weak self] in self?.send(request) } }
        }
    }
    private func take(_ line: String) {
        guard line.hasPrefix("data:"), let event = try? JSONDecoder().decode(Event.self, from: Data(line.dropFirst(5).utf8)) else { return }
        switch event {
        case .all(let all): projects = all.projects; threads = all.threads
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

// The address and code to reconnect with
#if os(macOS)
// The agent on this Mac leaves its code in a file only this user can read, so nothing secret is stored twice
enum Saved {
    static var local: String { (try? String(contentsOf: .applicationSupportDirectory.appending(path: "Dominion/code"), encoding: .utf8)) ?? "" }

    static func read() -> (address: String, code: String)? { UserDefaults.standard.string(forKey: "address").map { ($0, local) } }
    static func write(_ address: String, _ code: String) { if code == local { UserDefaults.standard.set(address, forKey: "address") } }
    static func clear() { UserDefaults.standard.removeObject(forKey: "address") }
}
#else
enum Saved {
    private static let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.dallascarraher.agent", kSecAttrAccount: "agent"]

    static func read() -> (address: String, code: String)? {
        var found: CFTypeRef?
        guard SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        let parts = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
    static func write(_ address: String, _ code: String) {
        clear()
        SecItemAdd(item.merging([kSecValueData: Data("\(address)\n\(code)".utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
    }
    static func clear() { SecItemDelete(item as CFDictionary) }
}
#endif
