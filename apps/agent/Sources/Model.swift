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
    var flag: Bool? { if case .bool(let x) = self { x } else { nil } }
    var array: [JSON] { if case .array(let x) = self { x } else { [] } }
}
extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(uniqueKeysWithValues: elements)) }
}

// The Messages API, which Anthropic and OpenRouter both speak. Blocks are kept as they came, because thinking blocks must go back unchanged.
// OpenAI's own Responses API is translated to and from the same blocks in Responses.swift.
struct Model: Sendable {
    var keys: [Account: String]
    private static let client = {
        var setup = HTTPClient.Configuration(timeout: .init(connect: .seconds(10), read: .minutes(5)))
        setup.connectionPool.retryConnectionEstablishment = false // or it retries in silence until the whole request times out
        return HTTPClient(configuration: setup)
    }()

    func reply(to messages: [JSON], in thread: String, choice: Choice, system: String, tools: JSON, used: @Sendable (JSON) async -> Void, text: @Sendable (String) async -> Void) async throws -> (blocks: [JSON], stop: String) {
        let account = choice.account, openAI = account == .openai || account == .chatgpt
        guard let key = keys[account] else { throw Failure(title: "\(account.name) is not connected.", detail: "Connect it again, or choose another model for this thread.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys // the same bytes every time, so the prompt cache holds
        var request = HTTPClientRequest(url: account.address + (openAI ? "/v1/responses" : "/v1/messages"))
        request.method = .POST
        request.headers = ["content-type": "application/json"]
        for (name, value) in account.headers(key) { request.headers.add(name: name, value: value) }
        request.body = .bytes(ByteBuffer(bytes: try encoder.encode(openAI ? Responses.body(messages.map(Self.pictured), thread: thread, choice: choice, system: system, tools: tools) : [
            "model": .string(Models.id(choice.model, on: account)), "output_config": ["effort": .string(choice.effort.rawValue)], "max_tokens": 64000, "stream": true, "cache_control": ["type": "ephemeral"],
            "system": .string(system), "tools": tools, "messages": .array(Self.readable(messages, by: choice.model)),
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
            if response.status == .ok { return try await openAI ? Responses.read(response.body, account, used, text) : read(response.body, used, text) }
            let detail = try? JSONDecoder().decode(JSON.self, from: Data(try await response.body.collect(upTo: 1 << 20).readableBytesView))
            if let limit = Responses.limit(detail?["error"], account) { throw limit }
            if response.status.code == 429 || response.status.code >= 500, attempt < 4 {
                let wait = response.headers.first(name: "retry-after").flatMap(Double.init) ?? Double(attempt * 2)
                try await Task.sleep(for: .seconds(min(wait, 60)))
                continue
            }
            throw Failure(title: response.status == .unauthorized ? "\(account.company) rejected your \(account.isPlan ? "sign-in" : "key")." : response.status == .paymentRequired ? "Your \(account.company) balance is too low." : "The model returned an error.",
                          detail: detail?["error"]?["message"]?.string ?? detail?["detail"]?.string ?? "Status \(response.status.code)")
        }
        fatalError()
    }

    // Each message says which family wrote it. Claude and GPT cannot read each other's reasoning, so it stays home.
    static func readable(_ messages: [JSON], by model: String) -> [JSON] {
        messages.compactMap { message in
            guard message["role"]?.string == "assistant" else { return pictured(message) }
            let own = (message["claude"]?.flag ?? true) == Models.isClaude(model)
            let blocks = (message["content"]?.array ?? []).filter { own || !["thinking", "redacted_thinking"].contains($0["type"]?.string) }.compactMap(Responses.plain)
            return blocks.isEmpty ? nil : ["role": "assistant", "content": .array(blocks)]
        }
    }

    // Pictures are kept as files, and go in here
    static func pictured(_ message: JSON) -> JSON {
        var message = message
        message["content"] = .array((message["content"]?.array ?? []).map { block in
            guard let path = block["source"]?["path"]?.string, let type = block["source"]?["media_type"] else { return block }
            guard let data = try? Data(contentsOf: URL(filePath: path)) else { return ["type": "text", "text": "[This picture is gone.]"] }
            return ["type": "image", "source": ["type": "base64", "media_type": type, "data": .string(data.base64EncodedString())]]
        })
        return message
    }

    private func read(_ body: HTTPClientResponse.Body, _ used: @Sendable (JSON) async -> Void, _ text: @Sendable (String) async -> Void) async throws -> (blocks: [JSON], stop: String) {
        var blocks: [JSON] = [], partial = "", stop: String?, usage: [String: JSON] = [:]
        // The first event counts what was read, and the last what was written. Later numbers replace earlier ones.
        func count(_ json: JSON?) { if case .object(let new)? = json { usage.merge(new.filter { $1.number != nil }) { $1 } } }
        func event(_ json: JSON) async throws {
            let i = blocks.count - 1
            switch json["type"]?.string {
            case "message_start": count(json["message"]?["usage"])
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
            case "message_delta": count(json["usage"]); stop = json["delta"]?["stop_reason"]?.string ?? stop
            case "error": throw Failure(title: "The model stopped partway.", detail: json["error"]?["message"]?.string ?? "")
            default: break
            }
        }
        do {
            try await Self.events(in: body, event)
            await used(.object(usage))
        } catch {
            await used(.object(usage)) // a reply that stops partway is billed too
            if error is Failure { throw error }
            try Task.checkCancellation()
            throw Failure.dropped
        }
        guard let stop else { throw Failure.dropped }
        return (blocks, stop)
    }
    static func events(in body: HTTPClientResponse.Body, _ event: (JSON) async throws -> Void) async throws {
        var line: [UInt8] = []
        for try await chunk in body {
            for byte in chunk.readableBytesView {
                if byte != 10 { line.append(byte); continue }
                if line.starts(with: Array("data:".utf8)), let json = try? JSONDecoder().decode(JSON.self, from: Data(line.dropFirst(5))) { try await event(json) }
                line.removeAll(keepingCapacity: true)
            }
        }
    }
}
