import AsyncHTTPClient
import Foundation
import NIOCore

enum JSON: Codable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSON]), object([String: JSON])

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
        else if let number = try? value.decode(Double.self) { self = .number(number) }
        else if let string = try? value.decode(String.self) { self = .string(string) }
        else if let array = try? value.decode([JSON].self) { self = .array(array) }
        else { self = .object(try value.decode([String: JSON].self)) }
    }
    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let x): try value.encode(x)
        case .number(let x): try value.encode(x)
        case .string(let x): try value.encode(x)
        case .array(let x): try value.encode(x)
        case .object(let x): try value.encode(x)
        }
    }
    subscript(key: String) -> JSON? {
        get { if case .object(let x) = self { x[key] } else { nil } }
        set { if case .object(var x) = self { x[key] = newValue; self = .object(x) } }
    }
    var string: String? { if case .string(let x) = self { x } else { nil } }
    var number: Double? { if case .number(let x) = self { x } else { nil } }
    var array: [JSON] { if case .array(let x) = self { x } else { [] } }
}
extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(uniqueKeysWithValues: elements)) }
}

// Claude's Messages API. Blocks are kept as they came, because thinking blocks must go back unchanged.
struct Model: Sendable {
    var key: String
    let address: String
    private static let client = {
        var setup = HTTPClient.Configuration(timeout: .init(connect: .seconds(10), read: .minutes(5)))
        setup.connectionPool.retryConnectionEstablishment = false // or it retries in silence until the whole request times out
        return HTTPClient(configuration: setup)
    }()

    func reply(to messages: [JSON], model: String, system: String, tools: JSON, text: @Sendable (String) async -> Void) async throws -> (blocks: [JSON], stop: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys // the same bytes every time, so the prompt cache holds
        var request = HTTPClientRequest(url: address + "/v1/messages")
        request.method = .POST
        request.headers = ["content-type": "application/json", "x-api-key": key, "anthropic-version": "2026-10-21"]
        request.body = .bytes(ByteBuffer(bytes: try encoder.encode([
            "model": .string(model), "max_tokens": 64000, "stream": true, "cache_control": ["type": "ephemeral"],
            "system": .string(system), "tools": tools, "messages": .array(messages),
        ] as JSON)))

        for attempt in 1... {
            let response: HTTPClientResponse
            do { response = try await Self.client.execute(request, timeout: .minutes(30)) }
            catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                if attempt < 4 { try await Task.sleep(for: .seconds(attempt * 2)); continue }
                throw Failure(title: "The model cannot be reached.", detail: "Check this Mac’s internet connection.")
            }
            if response.status == .ok { return try await read(response.body, text) }
            let detail = try? JSONDecoder().decode(JSON.self, from: Data(try await response.body.collect(upTo: 1 << 20).readableBytesView))
            if response.status.code == 429 || response.status.code >= 500, attempt < 4 {
                let wait = response.headers.first(name: "retry-after").flatMap(Double.init) ?? Double(attempt * 2)
                try await Task.sleep(for: .seconds(min(wait, 60)))
                continue
            }
            throw Failure(title: response.status == .unauthorized ? "The model rejected your API key." : "The model returned an error.",
                          detail: detail?["error"]?["message"]?.string ?? "Status \(response.status.code)")
        }
        fatalError()
    }

    private func read(_ body: HTTPClientResponse.Body, _ text: @Sendable (String) async -> Void) async throws -> (blocks: [JSON], stop: String) {
        var blocks: [JSON] = [], partial = "", stop: String?, line: [UInt8] = []
        func event(_ json: JSON) async throws {
            let i = blocks.count - 1
            switch json["type"]?.string {
            case "content_block_start": blocks.append(json["content_block"] ?? [:]); partial = ""
            case "content_block_delta":
                guard i >= 0, let delta = json["delta"] else { return }
                func grow(_ field: String) { blocks[i][field] = .string((blocks[i][field]?.string ?? "") + (delta[field]?.string ?? "")) }
                switch delta["type"]?.string {
                case "text_delta": grow("text"); await text(blocks[i]["text"]?.string ?? "")
                case "thinking_delta": grow("thinking")
                case "signature_delta": blocks[i]["signature"] = delta["signature"]
                case "input_json_delta": partial += delta["partial_json"]?.string ?? ""
                default: break
                }
            case "content_block_stop":
                if i >= 0, blocks[i]["type"]?.string == "tool_use", !partial.isEmpty {
                    blocks[i]["input"] = (try? JSONDecoder().decode(JSON.self, from: Data(partial.utf8))) ?? [:]
                }
            case "message_delta": stop = json["delta"]?["stop_reason"]?.string ?? stop
            case "error": throw Failure(title: "The model stopped partway.", detail: json["error"]?["message"]?.string ?? "")
            default: break
            }
        }
        do {
            for try await chunk in body {
                for byte in chunk.readableBytesView {
                    if byte != 10 { line.append(byte); continue }
                    if line.starts(with: Array("data:".utf8)), let json = try? JSONDecoder().decode(JSON.self, from: Data(line.dropFirst(5))) { try await event(json) }
                    line.removeAll(keepingCapacity: true)
                }
            }
        } catch let failure as Failure { throw failure }
        catch {
            try Task.checkCancellation()
            throw Failure(title: "The connection to the model dropped.", detail: "Nothing he saved is lost.")
        }
        guard let stop else { throw Failure(title: "The connection to the model dropped.", detail: "Nothing he saved is lost.") }
        return (blocks, stop)
    }
}
