import Foundation

// Runs the user's Claude Code for a thread that uses their Claude plan. Claude Code thinks and decides on its own. Its built-in
// tools are off, because they would act on the machine that keeps the keys. It gets the orb's tools from the agent instead.
extension ClaudeCode {
    enum Update {
        case text(String) // his message so far
        case used(JSON)
        case turn(blocks: [JSON], results: [JSON]) // a finished message, and what its tools returned
    }
    struct Forgotten: Error {} // Claude Code deletes old sessions

    static func run(_ content: [JSON], session: String, resume: Bool, choice: Choice, folder: URL, tools: (address: String, secret: String), on actor: isolated Agent, update: (Update) async -> Void) async throws {
        guard let program else { throw Failure(title: "Claude Code is not installed on \(place).", detail: "Install it, or choose another account from this thread’s menu.") }
        let work = folder.appending(path: "claude"), encoder = JSONEncoder()
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        // Files, because every program on the machine can read a command's arguments
        let setup = folder.appending(path: "claude-\(session).setup"), input = folder.appending(path: "claude-\(session).input")
        defer { for file in [setup, input] { try? FileManager.default.removeItem(at: file) } }
        let server: JSON = ["type": "http", "url": .string(tools.address), "headers": ["Authorization": .string("Bearer " + tools.secret)], "timeout": 2_000_000]
        try encoder.encode(["mcpServers": ["orb": server]] as JSON).write(to: setup)
        try (encoder.encode(["type": "user", "message": ["role": "user", "content": .array(content)]] as JSON) + Data("\n".utf8)).write(to: input)
        for file in [setup, input] { try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }

        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(filePath: program)
        process.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                             "--model", Models.id(choice.model, on: .claude), "--effort", choice.effort.rawValue, "--max-turns", "200", "--append-system-prompt", instructions,
                             "--tools", "", "--strict-mcp-config", "--mcp-config", setup.path, "--allowedTools", "mcp__orb__*", "--permission-mode", "dontAsk",
                             "--setting-sources", "", resume ? "--resume" : "--session-id", session]
        process.environment = environment.merging([
            "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1", "CLAUDE_CODE_MCP_AUTO_BACKGROUND_MS": "0", "CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT": "0", // a test run can take half an hour
        ]) { $1 }
        process.currentDirectoryURL = work
        process.standardInput = try FileHandle(forReadingFrom: input); process.standardOutput = output; process.standardError = errors

        func chunks(_ pipe: Pipe) -> AsyncStream<Data> {
            AsyncStream { stream in
                pipe.fileHandleForReading.readabilityHandler = { file in
                    let data = file.availableData
                    if data.isEmpty { file.readabilityHandler = nil; stream.finish() } else { stream.yield(data) }
                }
            }
        }
        let said = chunks(output), complaints = chunks(errors)
        let (exits, exit) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { exit.yield($0.terminationStatus); exit.finish() }
        try Task.checkCancellation()
        try process.run()
        let complaint = Task { var all = Data(); for await data in complaints { all += data }; return String(decoding: all, as: UTF8.self) }

        var reader = Reader(), line = Data(), code: Int32 = 0
        await withTaskCancellationHandler {
            for await data in said {
                for byte in data {
                    if byte != 10 { line.append(byte); continue }
                    if let event = try? JSONDecoder().decode(JSON.self, from: line) { for item in reader.read(event) { await update(item) } }
                    line.removeAll(keepingCapacity: true)
                }
            }
            for await status in exits { code = status }
        } onCancel: { process.terminate() }
        if let turn = reader.close() { await update(turn) } // also when he was stopped partway
        try Task.checkCancellation()

        let problem = await complaint.value
        if problem.contains("No conversation found") { throw Forgotten() }
        guard let result = reader.result else { throw Failure(title: "Claude Code stopped.", detail: problem.isEmpty ? "Exit code \(code)" : problem.lastLines) }
        if result["subtype"]?.string == "error_max_turns" { throw Failure(title: "He has taken 200 steps.", detail: "He paused so a loop cannot use up your plan.") }
        if result["is_error"]?.flag == true {
            try await ready() // a sign-in that has ended is why, if it is gone now
            throw Failure(title: "Claude Code could not go on.", detail: result["result"]?.string ?? result["errors"]?.array.compactMap(\.string).joined(separator: "\n") ?? "")
        }
    }
    // Before he starts, in words for the thread
    static func ready() async throws {
        do { try await check() } catch let rejected as Account.Rejected { throw Failure(title: "Your Claude plan cannot be used now.", detail: rejected.localizedDescription) }
    }

    // Puts one message together from the lines Claude Code prints. It prints each block of a message on its own.
    struct Reader {
        private var blocks: [JSON] = [], results: [JSON] = [], words = "", usage: [String: JSON] = [:]
        private(set) var result: JSON?

        mutating func read(_ line: JSON) -> [Update] {
            let content = line["message"]?["content"]?.array ?? []
            switch line["type"]?.string {
            case "stream_event": return read(event: line["event"] ?? [:])
            case "assistant":
                blocks += content.filter { ["text", "tool_use"].contains($0["type"]?.string) }.map { block in
                    var block = block
                    if let name = block["name"]?.string { block["name"] = .string(name.replacing("mcp__orb__", with: "")) }
                    return block
                }
            case "user":
                results += content.filter { $0["type"]?.string == "tool_result" }.map { block in
                    let text = block["content"]?.string ?? (block["content"]?.array ?? []).compactMap { $0["text"]?.string }.joined(separator: "\n")
                    return ["type": "tool_result", "tool_use_id": block["tool_use_id"] ?? "", "content": .string(text), "is_error": block["is_error"] ?? false]
                }
            case "result": result = line
            default: break
            }
            return []
        }
        private mutating func read(event: JSON) -> [Update] {
            func count(_ json: JSON?) { if case .object(let new)? = json { usage.merge(new.filter { $1.number != nil }) { $1 } } }
            switch event["type"]?.string {
            case "message_start":
                let turn = close()
                words = ""; usage = [:]
                count(event["message"]?["usage"])
                return [turn].compactMap { $0 }
            case "content_block_start" where event["content_block"]?["type"]?.string == "text":
                if !words.isEmpty { words += "\n\n" }
            case "content_block_delta":
                guard let text = event["delta"]?["text"]?.string else { return [] }
                words += text
                return [.text(words)]
            case "message_delta": count(event["usage"])
            case "message_stop": return [.used(.object(usage))]
            default: break
            }
            return []
        }
        mutating func close() -> Update? {
            if blocks.isEmpty { return nil }
            defer { blocks = []; results = [] }
            return .turn(blocks: blocks, results: results)
        }
    }

    // What happened before Claude Code joined a thread that another account started
    static func story(of messages: [JSON]) -> String {
        let lines = messages.flatMap { message -> [String] in
            let own = message["role"]?.string == "assistant"
            return (message["content"]?.array ?? []).compactMap { block in
                switch block["type"]?.string {
                case "text": (own ? "You: " : "User: ") + (block["text"]?.string ?? "")
                case "tool_use": "You used \(block["name"]?.string ?? "a tool"): " + String(String(decoding: (try? JSONEncoder().encode(block["input"] ?? [:])) ?? Data(), as: UTF8.self).prefix(2000))
                case "tool_result": "It returned: " + String((block["content"]?.string ?? "").prefix(2000))
                default: nil
                }
            }
        }
        return lines.joined(separator: "\n\n")
    }
}

// The tools as an MCP server, which is how Claude Code takes tools from others
enum ToolServer {
    static func answer(_ request: JSON, use: (String, JSON) async -> (text: String, failed: Bool)) async -> JSON? {
        guard let id = request["id"] else { return nil } // a notification
        func reply(_ result: JSON) -> JSON { ["jsonrpc": "2.0", "id": id, "result": result] }
        switch request["method"]?.string {
        case "initialize": return reply(["protocolVersion": request["params"]?["protocolVersion"] ?? "2025-11-25", "capabilities": ["tools": [:]], "serverInfo": ["name": "orb", "version": "1"]])
        case "ping": return reply([:])
        case "tools/list":
            return reply(["tools": .array(tools.array.map { tool in
                ["name": tool["name"] ?? "", "description": tool["description"] ?? "", "inputSchema": tool["input_schema"] ?? [:], "_meta": ["anthropic/maxResultSizeChars": 210_000]] // a long file is read whole
            })])
        case "tools/call":
            let used = await use(request["params"]?["name"]?.string ?? "", request["params"]?["arguments"] ?? [:])
            return reply(["content": [["type": "text", "text": .string(used.text)]], "isError": .bool(used.failed)])
        default: return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "There is no such method."]]
        }
    }
}
