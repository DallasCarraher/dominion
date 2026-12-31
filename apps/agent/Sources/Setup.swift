import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// What the Mac app and the agent inside it share. Both targets compile this file.

// The app sends one as a line of JSON when it starts the agent, and again after each change
// The agent answers with an AccountRequest when a phone connects or disconnects an account, so the app can keep the key.
nonisolated struct Setup: Codable, Sendable { let keys: [Account: String], projects: [String] }

nonisolated extension Account {
    var address: String {
        let environment = ProcessInfo.processInfo.environment
        return switch self {
        case .claude, .anthropic: environment["ANTHROPIC_BASE_URL"] ?? "https://api.anthropic.com"
        case .chatgpt, .openai: environment["OPENAI_BASE_URL"] ?? "https://api.openai.com"
        case .openrouter: environment["OPENROUTER_BASE_URL"] ?? "https://openrouter.ai/api"
        }
    }
    func headers(_ key: String) -> [String: String] {
        switch self {
        case .claude: [:] // Claude Code makes its own requests
        case .anthropic: ["anthropic-version": "2026-10-21", "x-api-key": key]
        case .openrouter: ["anthropic-version": "2026-10-21", "authorization": "Bearer \(key)"]
        case .openai: ["authorization": "Bearer \(key)"]
        case .chatgpt: ["authorization": "Bearer \(ChatGPT(key)?.access ?? "")"]
        }
    }

    struct Rejected: LocalizedError { let errorDescription: String? }
    // Asks the company whether the key works, without using the model
    func check(_ key: String) async throws {
        #if !os(iOS)
        if self == .claude { return try await ClaudeCode.check() }
        #endif
        var request = URLRequest(url: URL(string: address + (self == .openrouter ? "/v1/key" : "/v1/models"))!)
        for (name, value) in headers(key) { request.setValue(value, forHTTPHeaderField: name) }
        let status: Int?
        do { status = (try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode }
        catch { throw Rejected(errorDescription: "\(name) could not be checked. Is your Mac online?") }
        guard status == 200 else { throw Rejected(errorDescription: status == 401 ? "\(company) did not accept that \(isPlan ? "sign-in" : "key")." : "\(company) could not check it (status \(status ?? 0)).") }
    }
}

// A ChatGPT sign-in, kept as JSON where other accounts keep a key.
// https://developers.openai.com/siwc/token-sharing-open-source
nonisolated struct ChatGPT: Codable, Sendable {
    var access: String, refresh: String, expires: Date
    let client: String // the registration OpenAI made for this user
    static let resource = "https://api.openai.com/v1"
    static var server: String { ProcessInfo.processInfo.environment["OPENAI_AUTH_URL"] ?? "https://auth.openai.com" }

    init(access: String, refresh: String, expires: Date, client: String) { self.access = access; self.refresh = refresh; self.expires = expires; self.client = client }
    init?(_ key: String) {
        guard let saved = try? JSONDecoder().decode(ChatGPT.self, from: Data(key.utf8)) else { return nil }
        self = saved
    }
    var key: String { String(decoding: (try? JSONEncoder().encode(self)) ?? Data(), as: UTF8.self) }

    struct Tokens: Decodable { let access_token: String, refresh_token: String?, id_token: String?, expires_in: Double, scope: String? }
    struct SignedOut: Error {}
    static func ask(_ path: String, _ fields: [String: String]) async throws -> Data {
        var form = CharacterSet.alphanumerics
        form.insert(charactersIn: "-._~")
        var request = URLRequest(url: URL(string: server + path)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: form) ?? "")" }.joined(separator: "&").utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 400 || status == 401 { throw SignedOut() }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return data
    }
    func renewed() async throws -> ChatGPT {
        let new = try JSONDecoder().decode(Tokens.self, from: await Self.ask("/api/accounts/oauth/token", ["grant_type": "refresh_token", "client_id": client, "refresh_token": refresh, "resource": Self.resource]))
        return ChatGPT(access: new.access_token, refresh: new.refresh_token ?? refresh, expires: .now + new.expires_in, client: client)
    }
    // Ends the sign-in at OpenAI too
    func revoke() async throws {
        do { _ = try await Self.ask("/api/accounts/oauth/revoke", ["token": refresh, "token_type_hint": "refresh_token", "client_id": client]) }
        catch { throw Account.Rejected(errorDescription: "Disconnected here, but OpenAI did not confirm it. You can also remove Dominion in ChatGPT’s settings.") }
    }

    // OpenAI wants one lasting name for each machine that uses the plan
    static func host(in folder: URL) -> String {
        let file = folder.appending(path: "host")
        if let saved = try? String(contentsOf: file, encoding: .utf8), !saved.isEmpty { return saved }
        let new = "urn:uuid:" + UUID().uuidString.lowercased()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? new.write(to: file, atomically: true, encoding: .utf8)
        return new
    }
}

#if !os(iOS)
// The user's own Claude Code, as Anthropic publishes it, on the Mac or on their Fly.io machine. The user signs in to it, and Dominion never sees that sign-in:
// Anthropic does not let other apps offer Claude login or use a plan directly.
// https://code.claude.com/docs/en/legal-and-compliance
nonisolated enum ClaudeCode {
    static var place: String { CommandLine.arguments.contains("--cloud") ? "Fly.io" : "your Mac" }
    // An app opened from the Finder does not have the user's PATH
    static var program: String? {
        let environment = ProcessInfo.processInfo.environment, home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
        return ([environment["DOMINION_CLAUDE"]].compactMap { $0 } + folders.map { $0 + "/claude" }).first(where: FileManager.default.isExecutableFile)
    }
    // Without keys, which Claude Code would use instead of the plan, and without the one that reaches the orbs
    static var environment: [String: String] { ProcessInfo.processInfo.environment.filter { !["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "SPRITES_TOKEN"].contains($0.key) } }

    static func check() async throws {
        guard let program else { throw Account.Rejected(errorDescription: "Claude Code is not installed on \(place).") }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: program); process.arguments = ["auth", "status"]; process.environment = environment
        process.standardInput = FileHandle.nullDevice; process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        try process.run()
        let data = await Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }.value
        struct Status: Decodable { let loggedIn: Bool, authMethod: String }
        guard let status = try? JSONDecoder().decode(Status.self, from: data), status.loggedIn else { throw Account.Rejected(errorDescription: "Claude Code is not signed in on \(place). Run claude auth login there, then try again.") }
        guard ["claude.ai", "oauth_token"].contains(status.authMethod) else { throw Account.Rejected(errorDescription: "Claude Code on \(place) is signed in without a plan. Run claude auth login there, then try again.") }
    }
}
#endif

// This machine's own Tailscale address. Other networks use the same range, so only a tunnel counts.
nonisolated func tailscaleAddress() -> String? {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return nil }
    defer { freeifaddrs(first) }
    for item in sequence(first: first, next: { $0?.pointee.ifa_next }) {
        guard let item = item?.pointee, let address = item.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
        let name = String(cString: item.ifa_name)
        guard name.hasPrefix("utun") || name.hasPrefix("tailscale") else { continue }
        let bytes = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) } }
        if bytes[0] == 100, (64...127).contains(bytes[1]) { return bytes.map(String.init).joined(separator: ".") }
    }
    return nil
}
