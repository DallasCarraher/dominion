import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// What the agent needs when it runs by itself on Fly.io, where no Mac app keeps the accounts or picks the projects.

// Small secrets, each in a file only this user can read. Orbs run on other machines, so nothing he runs can reach them.
struct Vault: Sendable {
    let folder: URL

    func read(_ name: String) -> Data? { try? Data(contentsOf: folder.appending(path: name)) }
    func write(_ name: String, _ data: Data?) throws {
        let file = folder.appending(path: name)
        guard let data else { try? FileManager.default.removeItem(at: file); return }
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    var accounts: [Account: String] { read("accounts").flatMap { try? JSONDecoder().decode([Account: String].self, from: $0) } ?? [:] }
    var github: GitHub? { read("github").flatMap { try? JSONDecoder().decode(GitHub.self, from: $0) } }
}

// The user's GitHub token. The agent clones, fetches and pushes with it.
struct GitHub: Codable, Sendable {
    let token: String, login: String, name: String, email: String
    private static let environment = ProcessInfo.processInfo.environment
    private static let site = environment["GITHUB_URL"] ?? "https://github.com", api = environment["GITHUB_API_URL"] ?? "https://api.github.com"

    static func connect(_ token: String) async throws -> GitHub {
        struct User: Decodable { let login: String, id: Int, name: String? }
        let user = try JSONDecoder().decode(User.self, from: await ask("/user", token))
        return GitHub(token: token, login: user.login, name: user.name ?? user.login, email: "\(user.id)+\(user.login)@users.noreply.github.com")
    }
    // The ones he may push to, most recently used first
    func repositories() async throws -> [String] {
        struct Repository: Decodable { struct Rights: Decodable { let push: Bool? }; let full_name: String, permissions: Rights? }
        return try JSONDecoder().decode([Repository].self, from: await Self.ask("/user/repos?sort=pushed&per_page=100", token)).filter { $0.permissions?.push != false }.map(\.full_name)
    }
    private static func ask(_ path: String, _ token: String) async throws -> Data {
        var request = URLRequest(url: URL(string: api + path)!)
        for (name, value) in ["Authorization": "Bearer \(token)", "Accept": "application/vnd.github+json", "User-Agent": "Dominion"] { request.setValue(value, forHTTPHeaderField: name) }
        let answer: (Data, URLResponse)
        do { answer = try await URLSession.shared.data(for: request) } catch { throw Account.Rejected(errorDescription: "GitHub cannot be reached. Try again.") }
        let status = (answer.1 as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Account.Rejected(errorDescription: status == 401 ? "GitHub did not accept that token." : "GitHub could not answer (status \(status)).") }
        return answer.0
    }

    static func address(_ repository: String) -> String { "\(site)/\(repository).git" }
    // Through the environment, so the token is neither in the process list nor in the clone's settings
    var environment: [String: String] {
        ["GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "http.\(Self.site)/.extraHeader", "GIT_CONFIG_VALUE_0": "Authorization: Basic \(Data("x-access-token:\(token)".utf8).base64EncodedString())"]
    }
}
