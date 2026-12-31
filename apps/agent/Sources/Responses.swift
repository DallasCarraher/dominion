import AsyncHTTPClient
import Foundation

// OpenAI's Responses API, for an API key and for a ChatGPT plan. A plan allows only some fields:
// https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations
//
// Threads are kept as Messages API blocks, so a thread can change models. A block made from one of OpenAI's items also holds
// the item, which goes back unchanged. Reasoning exists only as an item.
enum Responses {
    static func body(_ messages: [JSON], thread: String, choice: Choice, system: String, tools: JSON) -> JSON {
        let functions = tools.array.map { tool -> JSON in
            ["type": "function", "name": tool["name"] ?? "", "description": tool["description"] ?? "", "parameters": tool["input_schema"] ?? [:], "strict": false]
        }
        return [
            "model": .string(Models.id(choice.model, on: choice.account)), "instructions": .string(system), "input": .array(messages.flatMap(input)),
            "tools": [["type": "namespace", "name": "orb", "description": "Work in the orb and talk to the user.", "tools": .array(functions)]],
            "reasoning": ["effort": .string(choice.effort.rawValue)], "prompt_cache_key": .string(thread), "store": false, "stream": true,
        ]
    }

    private static func input(_ message: JSON) -> [JSON] {
        let blocks = message["content"]?.array ?? []
        if message["role"]?.string == "assistant" {
            return blocks.compactMap { block in
                if let item = block["item"] { return item }
                switch block["type"]?.string {
                case "text": return ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": block["text"] ?? ""]]]
                case "tool_use":
                    let arguments = (try? JSONEncoder().encode(block["input"] ?? [:])) ?? Data()
                    return ["type": "function_call", "call_id": block["id"] ?? "", "namespace": "orb", "name": block["name"] ?? "", "arguments": .string(String(decoding: arguments, as: UTF8.self))]
                default: return nil // reasoning from another model
                }
            }
        }
        let results = blocks.filter { $0["type"]?.string == "tool_result" }.map { block -> JSON in
            ["type": "function_call_output", "call_id": block["tool_use_id"] ?? "", "output": block["content"] ?? ""]
        }
        let content = blocks.compactMap { block -> JSON? in
            switch block["type"]?.string {
            case "text": return ["type": "input_text", "text": block["text"] ?? ""]
            case "image": return ["type": "input_image", "image_url": .string("data:\(block["source"]?["media_type"]?.string ?? "");base64,\(block["source"]?["data"]?.string ?? "")")]
            default: return nil
            }
        }
        return results + (content.isEmpty ? [] : [["type": "message", "role": "user", "content": .array(content)]])
    }

    // A block as the Messages API knows it, or nil if it does not
    static func plain(_ block: JSON) -> JSON? {
        guard case .object(var fields) = block, fields["item"] != nil else { return block }
        fields["item"] = nil
        return fields["type"]?.string == "reasoning" ? nil : .object(fields)
    }
    private static func block(_ item: JSON) -> JSON {
        switch item["type"]?.string {
        case "message":
            let words = (item["content"]?.array ?? []).compactMap { $0["text"]?.string ?? $0["refusal"]?.string }.joined()
            return ["type": "text", "text": .string(words), "item": item]
        case "function_call":
            let arguments = try? JSONDecoder().decode(JSON.self, from: Data((item["arguments"]?.string ?? "").utf8))
            return ["type": "tool_use", "id": item["call_id"] ?? "", "name": item["name"] ?? "", "input": arguments ?? [:], "item": item]
        default: return ["type": "reasoning", "item": item]
        }
    }

    // Waiting does not help when a plan or a balance has run out
    static func limit(_ error: JSON?, _ account: Account) -> Failure? {
        switch error?["code"]?.string {
        case "subscription_sharing_usage_limit_exceeded": Failure(title: "You reached a limit of your ChatGPT plan.", detail: "It is a limit of the plan, or one you set for Dominion. You can also choose another account from this thread’s menu.", limit: true)
        case "subscription_sharing_user_not_eligible": Failure(title: "This ChatGPT plan cannot be used here.", detail: "Choose another account from this thread’s menu.")
        case "insufficient_quota": Failure(title: "Your \(account.company) balance is too low.", detail: error?["message"]?.string ?? "")
        default: nil
        }
    }

    static func read(_ body: HTTPClientResponse.Body, _ account: Account, _ used: @Sendable (JSON) async -> Void, _ text: @Sendable (String) async -> Void) async throws -> (blocks: [JSON], stop: String) {
        var blocks: [JSON] = [], words = "", stop: String?
        // Counted the way Anthropic does, where what came from the cache is not part of the input
        func count(_ usage: JSON?) async {
            let read = usage?["input_tokens"]?.number ?? 0, cached = usage?["input_tokens_details"]?["cached_tokens"]?.number ?? 0, stored = usage?["input_tokens_details"]?["cache_write_tokens"]?.number ?? 0
            await used(["input_tokens": .number(read - cached - stored), "cache_read_input_tokens": .number(cached), "cache_creation_input_tokens": .number(stored), "output_tokens": usage?["output_tokens"] ?? 0])
        }
        do {
            try await Model.events(in: body) { event in
                let response = event["response"]
                switch event["type"]?.string {
                case "response.output_text.delta": words += event["delta"]?.string ?? ""; await text(words)
                case "response.output_item.done":
                    guard let item = event["item"] else { return }
                    blocks.append(block(item))
                    if item["type"]?.string == "message" { words += "\n\n" }
                case "response.completed":
                    await count(response?["usage"])
                    stop = blocks.contains { $0["type"]?.string == "tool_use" } ? "tool_use" : "end_turn"
                case "response.incomplete":
                    await count(response?["usage"])
                    stop = response?["incomplete_details"]?["reason"]?.string == "content_filter" ? "refusal" : "max_tokens"
                case "response.failed", "error":
                    await count(response?["usage"])
                    let error = response?["error"] ?? event["error"] ?? event
                    throw limit(error, account) ?? Failure(title: "The model stopped partway.", detail: error["message"]?.string ?? "")
                default: break
                }
            }
        } catch {
            if error is Failure { throw error }
            try Task.checkCancellation()
            throw Failure.dropped
        }
        guard let stop else { throw Failure.dropped }
        return (blocks, stop)
    }
}
