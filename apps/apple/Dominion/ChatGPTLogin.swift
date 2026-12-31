import AuthenticationServices
import CryptoKit
import Network
import Security
import SwiftUI

// Connects a ChatGPT plan the way OpenAI describes for apps that run on the user's own machine. The user approves Dominion on
// OpenAI's page, and Dominion gets a sign-in that can only spend the plan.
// https://developers.openai.com/siwc/token-sharing-open-source/sign-in
struct ChatGPTLogin {
    // The registration OpenAI made for this user. Signing in again uses the same one, also after disconnecting.
    struct Known: Codable { let client: String, subject: String, email: String? }
    static var known: Known? {
        get { UserDefaults.standard.data(forKey: "chatgpt").flatMap { try? JSONDecoder().decode(Known.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "chatgpt") }
    }
    let host: String // the machine that will use the plan

    // Returns what the agent keeps
    func run(in browser: WebAuthenticationSession, fresh: Bool) async throws -> String {
        let known = fresh ? nil : Self.known, secret = random(), state = random(), nonce = random()
        let door = try await Door()
        defer { door.close() }
        var page = URLComponents(string: ChatGPT.server + "/api/accounts/authorize")!
        page.queryItems = [
            .init(name: "client_id", value: known?.client ?? "dynamic_agent_client"), .init(name: "ext_agent_host_id", value: host), .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: door.address), .init(name: "scope", value: "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"),
            .init(name: "resource", value: ChatGPT.resource), .init(name: "state", value: state), .init(name: "nonce", value: nonce),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "code_challenge", value: plain(Data(SHA256.hash(data: Data(secret.utf8))))),
        ] + (known == nil ? [.init(name: "agent_name_hint", value: "Dominion")] : [])
        if let email = known?.email { page.queryItems?.append(.init(name: "login_hint", value: email)) }

        let back = try await browser.authenticate(using: page.url!, callback: .customScheme("dominion"), additionalHeaderFields: [:])
        let items = Dictionary((URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
        guard items["state"] == state else { throw trouble("The answer did not come from this sign-in. Try again.") }
        if items["error"] == "access_denied" { throw trouble("ChatGPT was not connected, because it was not approved.") }
        guard let code = items["code"], let client = items["client_id"] ?? known?.client, known == nil || client == known?.client else { throw trouble("OpenAI did not finish the sign-in. Try again.") }

        let tokens: ChatGPT.Tokens
        do {
            tokens = try JSONDecoder().decode(ChatGPT.Tokens.self, from: await ChatGPT.ask("/api/accounts/oauth/token", [
                "grant_type": "authorization_code", "client_id": client, "code": code, "code_verifier": secret, "redirect_uri": door.address, "resource": ChatGPT.resource,
            ]))
        } catch { throw trouble("OpenAI did not finish the sign-in. Try again.") }
        let person = try await person(tokens.id_token ?? "", client: client, nonce: nonce)
        guard known == nil || person.sub == known?.subject else { throw trouble("That is another ChatGPT account. Choose “Use another account” to connect it.") }
        guard tokens.scope?.split(separator: " ").contains("chatgpt.tokens.use.direct") == true, let refresh = tokens.refresh_token else { throw trouble("You signed in, but did not let Dominion use your plan. Try again and allow it.") }
        Self.known = Known(client: client, subject: person.sub, email: person.email)
        return ChatGPT(access: tokens.access_token, refresh: refresh, expires: .now + tokens.expires_in, client: client).key
    }

    private func trouble(_ text: String) -> Account.Rejected { Account.Rejected(errorDescription: text) }
    private func plain(_ data: Data) -> String { data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
    private func random() -> String { plain(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }
    private func raw(_ text: some StringProtocol) -> Data? {
        let text = String(text).replacing("-", with: "+").replacing("_", with: "/")
        return Data(base64Encoded: text + String(repeating: "=", count: (4 - text.count % 4) % 4))
    }

    // Who signed in, once OpenAI's signature is checked
    private struct Person: Decodable {
        let iss: String, sub: String, aud: Audience, exp: Double, nonce: String?, email: String?
        enum Audience: Decodable {
            case one(String), many([String])
            init(from decoder: any Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let one = try? value.decode(String.self) { self = .one(one) } else { self = .many(try value.decode([String].self)) }
            }
            func includes(_ name: String) -> Bool { switch self { case .one(let one): one == name; case .many(let all): all.contains(name) } }
        }
    }
    private func person(_ token: String, client: String, nonce: String) async throws -> Person {
        struct Head: Decodable { let kid: String, alg: String }
        struct Keys: Decodable { struct Key: Decodable { let kid: String?, kty: String, n: String?, e: String? }; let keys: [Key] }
        let parts = token.split(separator: "."), refused = trouble("OpenAI’s answer could not be verified. Try again.")
        guard parts.count == 3, let head = raw(parts[0]).flatMap({ try? JSONDecoder().decode(Head.self, from: $0) }), head.alg == "RS256", let signature = raw(parts[2]),
              let list = try? await URLSession.shared.data(from: URL(string: ChatGPT.server + "/.well-known/jwks.json")!).0,
              let key = try? JSONDecoder().decode(Keys.self, from: list).keys.first(where: { $0.kid == head.kid && $0.kty == "RSA" }), let n = key.n.flatMap({ raw($0) }), let e = key.e.flatMap({ raw($0) }),
              let lock = SecKeyCreateWithData(sequence([number(n), number(e)]) as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
              SecKeyVerifySignature(lock, .rsaSignatureMessagePKCS1v15SHA256, Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil),
              let person = raw(parts[1]).flatMap({ try? JSONDecoder().decode(Person.self, from: $0) }),
              person.iss == ChatGPT.server, person.aud.includes(client), person.exp > Date.now.timeIntervalSince1970 - 60, person.nonce == nonce else { throw refused }
        return person
    }
    // Apple wants an RSA key in DER: a sequence of two numbers
    private func der(_ tag: UInt8, _ body: Data) -> Data {
        var size: [UInt8] = [], n = body.count
        while n > 0 { size.insert(UInt8(n & 255), at: 0); n >>= 8 }
        return Data([tag] + (body.count < 128 ? [UInt8(body.count)] : [0x80 | UInt8(size.count)] + size)) + body
    }
    private func number(_ data: Data) -> Data { der(2, (data.first ?? 0) > 127 ? Data([0]) + data : data) }
    private func sequence(_ parts: [Data]) -> Data { der(0x30, parts.reduce(Data(), +)) }
}

// OpenAI sends the browser back to an address on this device. This answers there, and passes the browser on to the app.
private final class Door: Sendable {
    private let listener: NWListener
    let address: String

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { visitor in
            visitor.start(queue: .main)
            visitor.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let words = String(decoding: data ?? Data(), as: UTF8.self).split(separator: "\r\n").first?.split(separator: " ") ?? []
                let path = words.count > 1 ? words[1] : ""
                let answer = path.hasPrefix("/auth/callback?") ? "HTTP/1.1 302 Found\r\nLocation: dominion://chatgpt?\(path.dropFirst(15))" : "HTTP/1.1 404 Not Found"
                visitor.send(content: Data((answer + "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").utf8), completion: .contentProcessed { _ in visitor.cancel() })
            }
        }
        let (states, state) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { state.yield($0) }
        listener.start(queue: .main)
        for await now in states {
            if case .ready = now { break }
            if case .failed(let error) = now { throw error }
        }
        self.listener = listener
        address = "http://127.0.0.1:\(listener.port?.rawValue ?? 0)/auth/callback"
    }
    func close() { listener.cancel() }
}
