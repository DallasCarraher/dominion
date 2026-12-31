import Foundation

// What the agent sends and the app shows. Both targets compile this file.

nonisolated enum Status: String, Codable, Sendable {
    case waking, working, asks, stuck, lost, done, asleep

    var name: String {
        switch self {
        case .waking: "Waking"
        case .working: "Working"
        case .asks: "Needs you"
        case .stuck: "Stuck"
        case .lost: "Orb lost"
        case .done: "Done"
        case .asleep: "Asleep"
        }
    }
}

nonisolated struct Action: Codable, Hashable, Sendable {
    let id: String, label: String
    static let usage = Action(id: "usage", label: "Manage usage") // the app opens ChatGPT's settings, and the agent never sees it
}

nonisolated struct Question: Codable, Sendable {
    let status: Status, title: String, detail: String, actions: [Action]
    var outcome: String?
}
nonisolated struct Edit: Codable, Sendable { let verb: String, file: String, diff: String }

nonisolated struct Entry: Codable, Identifiable, Sendable {
    enum Kind: Codable, Sendable {
        case user(String), say(String), note(String)
        case files([String]) // names of what the user attached
        case tool(verb: String, target: String, result: String)
        case edit(Edit)
        case question(Question)
        case done(title: String, next: [Action])
    }
    let id: UUID
    var kind: Kind
    init(_ kind: Kind) { id = UUID(); self.kind = kind }
}

nonisolated struct AgentThread: Codable, Identifiable, Sendable {
    let id: String
    var title: String
    let project: String, branch: String
    var status: Status, activity = "", log: [Entry]
    var changes: [Edit]? // the whole diff, when the agent has read it from the orb
    var choice: Choice? // these are missing from threads saved by older versions
    var spent: [Spending]?
    var context: Int? // tokens in the last request
    var pinned: Bool?
    var archived: Bool?
    var shipped: Bool? // nothing changed since his work was pushed, or added to a repository without a remote

    init(id: String, title: String, project: String, branch: String, status: Status, activity: String = "", choice: Choice? = nil, log: [Entry]) {
        self.id = id; self.title = title; self.project = project; self.branch = branch
        self.status = status; self.activity = activity; self.choice = choice; self.log = log
    }

    var needsYou: Bool { [.asks, .stuck, .lost].contains(status) }
    var isBusy: Bool { status == .working || status == .waking }
    var edits: [Edit] { changes ?? log.compactMap { if case .edit(let edit) = $0.kind { edit } else { nil } } }
    var next: [Action] { if status == .done, case .done(_, let next)? = log.last?.kind { next } else { [] } }
    var summary: String {
        if isBusy { return activity }
        if status == .asleep { return status.name }
        switch log.last?.kind {
        case .question(let q)?: return q.title
        case .done(let title, _)?: return title
        case .user(let text)?, .say(let text)?, .note(let text)?: return text
        default: return status.name
        }
    }
    mutating func settle(_ outcome: String) {
        for i in log.indices {
            if case .question(var q) = log[i].kind, q.outcome == nil { q.outcome = outcome; log[i].kind = .question(q) }
        }
    }
    static func title(_ text: String) -> String {
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        return line.count > 40 ? line.prefix(39).trimmingCharacters(in: .whitespaces) + "…" : line
    }
}

nonisolated func countedLines(_ edits: [Edit]) -> (added: Int, removed: Int) {
    let lines = edits.flatMap { $0.diff.split(separator: "\n") }
    return (lines.count { $0.hasPrefix("+") }, lines.count { $0.hasPrefix("-") })
}
nonisolated func changedLines(_ edits: [Edit]) -> String {
    let lines = countedLines(edits)
    return "+\(lines.added) −\(lines.removed)"
}

nonisolated struct Snapshot: Codable, Sendable {
    var projects: [String], threads: [AgentThread], accounts: [Account]?
    var host: String? // what OpenAI calls this machine
    var cloud: Cloud? // set when the agent runs by itself, away from a Mac
}
nonisolated struct Cloud: Codable, Sendable { let github: String?, shell: String? } // who is signed in to GitHub, and where SSH opens a shell
nonisolated struct GitHubRequest: Codable, Sendable { let token: String? } // no token disconnects it
nonisolated struct ProjectRequest: Codable, Sendable { let repository: String, add: Bool } // owner/name

nonisolated enum Event: Codable, Sendable {
    case all(Snapshot)
    case thread(AgentThread)
    case entry(thread: String, Entry) // one new or growing entry, so streamed text stays small
}

// The app picks a new thread's id, so it can open the thread before the agent answers
nonisolated struct NewThreadRequest: Codable, Sendable { let id: String, project: String, text: String, model: String, account: Account?, effort: Effort?, files: [Attachment]? }
nonisolated struct ReplyRequest: Codable, Sendable { let text: String, files: [Attachment]? }
nonisolated struct Attachment: Codable, Sendable { let name: String, data: Data }
nonisolated struct AnswerRequest: Codable, Sendable { let action: String }

// Only what should change is set
nonisolated struct EditRequest: Codable, Sendable {
    var choice: Choice?, title: String?, pinned: Bool?, archived: Bool?
}
// What the buttons above the message box ask for
nonisolated enum Chore: String, Codable, Sendable {
    case ship, review, security, restack, rebase
    var name: String { self == .security ? "Security Review" : rawValue.capitalized }
}
nonisolated struct ChoreRequest: Codable, Sendable { let chore: Chore, archive: Bool }
nonisolated struct AccountRequest: Codable, Sendable { let account: Account, key: String? } // no key disconnects it

// Who bills for the model
nonisolated enum Account: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    case claude, chatgpt, anthropic, openai, openrouter

    var name: String {
        switch self {
        case .claude: "Claude plan"
        case .chatgpt: "ChatGPT plan"
        case .anthropic: "Anthropic API key"
        case .openai: "OpenAI API key"
        case .openrouter: "OpenRouter"
        }
    }
    var company: String {
        switch self {
        case .claude, .anthropic: "Anthropic"
        case .chatgpt, .openai: "OpenAI"
        case .openrouter: "OpenRouter"
        }
    }
    var isPlan: Bool { self == .claude || self == .chatgpt } // a subscription, so a request has no price of its own
}

nonisolated enum Effort: String, Codable, CaseIterable, Sendable {
    case low, medium, high, max
    var name: String { rawValue.capitalized }
}

nonisolated struct Choice: Codable, Hashable, Sendable {
    var model = Models.names[0], account = Account.claude, effort = Effort.medium

    // The nearest choice these accounts can pay for. One that works stays as it is.
    func usable(with accounts: [Account]) -> Choice? {
        for name in [model] + Models.names {
            let payers = Models.accounts(for: name).filter(accounts.contains)
            if let payer = payers.contains(account) ? account : payers.first { return Choice(model: name, account: payer, effort: effort) }
        }
        return nil
    }
}

// What one model used on one account
nonisolated struct Spending: Codable, Sendable {
    let account: Account, model: String
    var read = 0, cached = 0, wrote = 0 // tokens. Cached ones are part of read.
    var cost: Double? = 0 // dollars, or nil once the account has not said
}

nonisolated enum Models {
    static let names = ["Opus 5.6", "Sonnet 5.6", "Haiku 5.5", "GPT-6.3 Astra", "GPT-6.2 Sol"]
    static func isClaude(_ name: String) -> Bool { !name.hasPrefix("GPT") }
    static func accounts(for name: String) -> [Account] { !names.contains(name) ? [] : isClaude(name) ? [.claude, .anthropic, .openrouter] : [.chatgpt, .openai, .openrouter] }
    static func id(_ name: String, on account: Account) -> String {
        let slug = name.lowercased().replacing(" ", with: "-")
        if account == .openrouter { return (isClaude(name) ? "anthropic/claude-" : "openai/") + slug }
        return isClaude(name) ? "claude-" + slug.replacing(".", with: "-") : slug
    }
}
