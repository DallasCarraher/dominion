import Foundation

let instructions = """
    You are Dominion, a coding agent. You work alone inside an orb: a Linux container that holds a copy of the user's \
    Git repository in /work, on a branch of its own. You may read, change, install and run anything there. The user's Mac and \
    remotes are out of reach, and your work is committed for you when you finish, so do not push or commit.

    Read the code before you change it. Make the smallest change that does the job, follow the style around it, and check it by \
    running it or its tests. Say what you find in a sentence or two as you go. Never claim a check passed unless you ran it.

    Use ask only when the user has to choose or approve something you cannot settle yourself.

    When you are finished, end with a last paragraph of one plain sentence under 90 characters that states the outcome.
    """

let tools: JSON = [
    tool("shell", "Run a bash command in the orb. Returns its output and exit code. Start servers in the background and send their output to a file.",
         ["command": ["type": "string"], "seconds": ["type": "integer", "description": "Time limit. Default 120, at most 1800."]], required: ["command"]),
    tool("read", "Read a text file, with line numbers.",
         ["path": ["type": "string", "description": "Relative to /work, or absolute."], "from": ["type": "integer", "description": "First line. Default 1."], "lines": ["type": "integer", "description": "How many lines. Default 1000."]], required: ["path"]),
    tool("edit", "Replace one exact piece of text in a file. The old text must appear exactly once.",
         ["path": ["type": "string"], "old": ["type": "string"], "new": ["type": "string"]], required: ["path", "old", "new"]),
    tool("write", "Create a file, or replace all of it.",
         ["path": ["type": "string"], "text": ["type": "string"]], required: ["path", "text"]),
    tool("ask", "Ask the user one question and stop until they answer. They see the options as buttons, and can also type a reply.",
         ["question": ["type": "string", "description": "Under 60 characters."], "detail": ["type": "string", "description": "What they need to know to decide, in one or two sentences."],
          "options": ["type": "array", "items": ["type": "string"], "description": "Two or three short labels, the one you suggest first."]], required: ["question", "detail", "options"]),
]

private func tool(_ name: String, _ description: String, _ properties: JSON, required: JSON) -> JSON {
    ["name": .string(name), "description": .string(description), "input_schema": ["type": "object", "properties": properties, "required": required]]
}

extension Orb {
    // Runs one tool. The text goes to the model, and the entry goes to the app.
    func use(_ name: String, _ input: JSON) async throws -> (text: String, failed: Bool, entry: Entry.Kind?) {
        func missing(_ field: String) -> (String, Bool, Entry.Kind?) { ("The \(field) argument is missing.", true, nil) }
        let path = input["path"]?.string ?? ""
        switch name {
        case "shell":
            guard let command = input["command"]?.string else { return missing("command") }
            let seconds = Int(min(max(input["seconds"]?.number ?? 120, 1), 1800))
            let output = try await shell(command, seconds: seconds)
            let result = output.code == 0 ? "" : output.code == 124 ? "stopped after \(seconds) s" : "failed, exit \(output.code)"
            let text = output.text + (output.text.isEmpty ? output.errors : "")
            return (text + "\n[exit code \(output.code)]", output.code != 0, .tool(verb: "Ran", target: AgentThread.title(command), result: result))
        case "read":
            guard !path.isEmpty else { return missing("path") }
            let from = Int(max(input["from"]?.number ?? 1, 1)), count = Int(min(max(input["lines"]?.number ?? 1000, 1), 5000))
            let output = try await script(#"[ -f "$1" ] || { echo "No such file: $1" >&2; exit 1; }; awk -v a="$2" -v b="$3" 'NR>=a && NR<a+b {printf "%d\t%s\n", NR, substr($0,1,2000)}' "$1" | head -c 200000"#, [path, String(from), String(count)])
            return output.code == 0 ? (output.text.isEmpty ? "[empty]" : output.text, false, .tool(verb: "Read", target: path, result: "")) : (output.errors, true, nil)
        case "edit":
            guard !path.isEmpty else { return missing("path") }
            guard let old = input["old"]?.string, !old.isEmpty, let new = input["new"]?.string else { return missing("old or new") }
            let file = try await script(#"cat -- "$1""#, [path])
            guard file.code == 0 else { return (file.errors, true, nil) }
            guard let text = String(data: file.data, encoding: .utf8) else { return ("That file is not UTF-8 text.", true, nil) }
            let found = text.ranges(of: old)
            guard found.count == 1 else { return (found.isEmpty ? "The old text is not in the file." : "The old text appears \(found.count) times. Include more of what surrounds it.", true, nil) }
            if let problem = try await put(path, text.replacingCharacters(in: found[0], with: new)) { return (problem, true, nil) }
            return ("Edited.", false, .edit(Edit(verb: "Edited", file: path, diff: marked("-", old) + "\n" + marked("+", new))))
        case "write":
            guard !path.isEmpty else { return missing("path") }
            guard let text = input["text"]?.string else { return missing("text") }
            if let problem = try await put(path, text) { return (problem, true, nil) }
            return ("Written.", false, .edit(Edit(verb: "Wrote", file: path, diff: marked("+", text))))
        default: return ("There is no tool called \(name).", true, nil)
        }
    }

    private func put(_ path: String, _ text: String) async throws -> String? {
        let output = try await script(#"mkdir -p -- "$(dirname -- "$1")" && cat > "$1""#, [path], input: Data(text.utf8))
        return output.code == 0 ? nil : output.errors
    }
    private func marked(_ sign: String, _ text: String) -> String {
        (text.hasSuffix("\n") ? String(text.dropLast()) : text).split(separator: "\n", omittingEmptySubsequences: false).map { sign + $0 }.joined(separator: "\n")
    }
}
