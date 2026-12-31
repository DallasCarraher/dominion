import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1

// Fly.io's Sprites: small Linux machines in the user's own Fly.io account, which sleep when nothing uses them.
// https://docs.fly.io/sprites/api/2026-12-01/index.md
struct Sprites: Sendable {
    let token: String
    private static let server = ProcessInfo.processInfo.environment["SPRITES_URL"] ?? "https://api.sprites.dev"
    private static let client = {
        var setup = HTTPClient.Configuration(timeout: .init(connect: .seconds(10), read: .minutes(11))) // a silent command may take 10
        setup.connectionPool.retryConnectionEstablishment = false
        return HTTPClient(configuration: setup)
    }()

    struct Trouble: Error { let status: Int, code: String, message: String }

    // Most answers are one JSON object, and the ones that take a while are one per line. An error can come after status 200.
    @discardableResult
    func call(_ method: HTTPMethod, _ path: String, _ body: ByteBuffer? = nil, type: String = "application/json", line: (JSON) throws -> Void = { _ in }) async throws -> JSON {
        var request = HTTPClientRequest(url: Self.server + "/v1/" + path)
        request.method = method
        request.headers = ["authorization": "Bearer \(token)", "sprites-api-version": "2026-12-01", "content-type": type]
        if let body { request.body = .bytes(body) }
        for attempt in 1... {
            let response: HTTPClientResponse
            do { response = try await Self.client.execute(request, timeout: .minutes(12)) }
            catch {
                try Task.checkCancellation()
                throw Failure(title: "Fly.io cannot be reached.", detail: "")
            }
            let status = Int(response.status.code)
            var last = JSON.null, rest = Data()
            func take(_ bytes: Data) throws {
                guard let json = try? JSONDecoder().decode(JSON.self, from: bytes) else { return }
                last = json
                if status < 300, json["type"]?.string != "error" { try line(json) }
            }
            do {
                for try await chunk in response.body {
                    var bytes = chunk.readableBytesView
                    while let end = bytes.firstIndex(of: 10) {
                        rest.append(contentsOf: bytes[..<end])
                        try take(rest)
                        rest = Data(); bytes = bytes[(end + 1)...]
                    }
                    rest.append(contentsOf: bytes)
                }
                try take(rest)
            } catch {
                try Task.checkCancellation()
                throw Failure(title: "The connection to Fly.io dropped.", detail: "Nothing he saved is lost.")
            }
            if status < 300, last["type"]?.string != "error" { return last }
            // Nothing ran yet, so asking again is safe
            let code = last["error"]?["code"]?.string ?? last["code"]?.string ?? ""
            if status == 429 && code != "org_limit_exceeded" || code == "name_being_deleted", attempt < 4 {
                try await Task.sleep(for: .seconds(min(response.headers.first(name: "retry-after").flatMap(Double.init) ?? 5, 60)))
                continue
            }
            throw Trouble(status: status, code: code, message: last["error"]?["message"]?.string ?? last["error"]?.string ?? last["message"]?.string ?? "Status \(status)")
        }
        fatalError()
    }
    func call(_ method: HTTPMethod, _ path: String, _ body: JSON) async throws -> JSON {
        try await call(method, path, ByteBuffer(bytes: JSONEncoder().encode(body)))
    }

    // Commands take no input here, so it goes in as files first. One file holds at most 16 MB.
    func execute(_ command: [String], on name: String, folder: String, input: Data?) async throws -> Output {
        guard let input else { return try await execute(command, on: name, folder: folder) }
        let place = "/tmp/dominion-\(UUID().uuidString)", size = 12 << 20
        for (n, start) in stride(from: 0, to: max(input.count, 1), by: size).enumerated() {
            let part = input.dropFirst(start).prefix(size)
            try await call(.PUT, "sprites/\(name)/fs/write?path=\(place)/\(String(format: "%05d", n))&mode=0600", ByteBuffer(bytes: part), type: "application/octet-stream")
        }
        return try await execute(["bash", "-c", #"p=$1; shift; cat "$p"/* | "$@"; code=${PIPESTATUS[1]}; rm -rf "$p"; exit $code"#, "orb", place] + command, on: name, folder: folder)
    }
    private func execute(_ command: [String], on name: String, folder: String) async throws -> Output {
        var out = Data(), errors = Data(), code: Int32?
        try await call(.POST, "sprites/\(name)/exec", ByteBuffer(bytes: JSONEncoder().encode([
            "argv": .array(command.map(JSON.string)), "dir": .string(folder), "timeout_ms": 600_000, "output_encoding": "base64", "max_output_bytes": 1,
        ] as JSON))) { event in
            let data = event["data"]?.string.flatMap { Data(base64Encoded: $0) } ?? Data()
            switch event["type"]?.string {
            case "stdout": out += data
            case "stderr": errors += data
            case "exec": code = event["exit_status"]?.number.map { Int32($0) }
            default: break
            }
        }
        guard let code else { throw Failure(title: "The connection to Fly.io dropped.", detail: "Nothing he saved is lost.") }
        return Output(code: code, data: out, errors: String(decoding: errors, as: UTF8.self))
    }
}

extension Failure {
    // Fly.io's own words, except where the user can do something about it
    init(_ title: String, _ trouble: Sprites.Trouble) {
        self = switch (trouble.status, trouble.code) {
        case (401, _): Failure(title: "Fly.io no longer accepts Dominion’s access.", detail: "Connect Fly.io again.")
        case (402, _): Failure(title: "Your Fly.io account needs a payment method or more credit.", detail: trouble.message)
        case (_, "org_limit_exceeded"), (_, "sprite_spend_limit_reached"): Failure(title: "You reached a limit of your Fly.io account.", detail: trouble.message)
        default: Failure(title: title, detail: trouble.message)
        }
    }
}
