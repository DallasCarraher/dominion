import Foundation

let instructions = """
    You are Dominion, a coding agent. You work alone inside an orb: a Linux container that holds a copy of the user's \
    Git repository in /work, on a branch of its own. You may read, change, install and run anything there. The user's Mac is out of \
    reach. Your work is committed for you when you finish, so do not commit or push unless the user asks you to ship. The orb \
    has no access to the Git remote: only the fetch and push tools reach it.

    Read the code before you change it. Make the smallest change that does the job, follow the style around it, and check it by \
    running it or its tests. Say what you find in a sentence or two as you go. Never claim a check passed unless you ran it.

    Files the user attaches are in /attachments. They are not part of the repository.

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
    tool("fetch", "Fetch origin through the user's Mac. Updates origin/HEAD in /work, with full history. Use it instead of git fetch.", [:], required: []),
    tool("push", "Push the commit at HEAD in /work to the default branch of origin, through the user's Mac. Use it instead of git push. It works only after the user pressed Ship, and never forces.", [:], required: []),
    tool("ask", "Ask the user one question and stop until they answer. They see the options as buttons, and can also type a reply.",
         ["question": ["type": "string", "description": "Under 60 characters."], "detail": ["type": "string", "description": "What they need to know to decide, in one or two sentences."],
          "options": ["type": "array", "items": ["type": "string"], "description": "Two or three short labels, the one you suggest first."]], required: ["question", "detail", "options"]),
]

private func tool(_ name: String, _ description: String, _ properties: JSON, required: JSON) -> JSON {
    ["name": .string(name), "description": .string(description), "input_schema": ["type": "object", "properties": properties, "required": required]]
}

extension Chore {
    // What he is told. The base is the commit his work started from.
    func prompt(base: String) -> String {
        switch self {
        case .ship: """
            Ship all committed and uncommitted changes to origin/HEAD. Commit any uncommitted changes before pushing. If push fails because origin/HEAD is ahead, rebase and resolve merge conflicts, checking with me before proceeding if there are any substantive conflicts, then push again.

            Fetch origin and rebase onto latest origin/HEAD, then run the full test suite before pushing. Do not repeat it after a later fetch, rebase, or rejected push unless conflict resolution or other local edits changed files after the successful test run. Ignore a failing check from the test suite only after verifying that the same check also fails on origin/HEAD without this thread's changes.
            """
        case .review: "Review all of your changes since \(base) as a skeptical colleague would. Look for bugs, missed cases, needless code and missing checks. Fix what is clearly wrong, check it, and tell me what you found and what you left."
        case .security: "Review all of your changes since \(base) for security problems: injection, missing permission checks, leaked secrets, unsafe input and risky dependencies. Do not change anything. List each problem with its file, how it could be abused and the fix, most serious first. If there are none, say so."
        case .restack: "Reorganize your commits since \(base) into a few logical ones that are easy to review, each with a clear message. For this you may commit and rewrite history after \(base). The files must end up exactly as they are now, so compare them before and after."
        case .rebase: "My latest commit is in this repository as refs/dominion/latest. Rebase your branch onto it. For this you may commit and rewrite your own commits. Resolve conflicts so both sides keep their intent, then run the tests again."
        }
    }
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
