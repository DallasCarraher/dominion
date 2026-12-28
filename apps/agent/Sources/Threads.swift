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

nonisolated struct Action: Codable, Hashable, Sendable { let id: String, label: String }

nonisolated struct Question: Codable, Sendable {
    let status: Status, title: String, detail: String, actions: [Action]
    var outcome: String?
}
nonisolated struct Edit: Codable, Sendable { let verb: String, file: String, diff: String }

nonisolated struct Entry: Codable, Identifiable, Sendable {
    enum Kind: Codable, Sendable {
        case user(String), say(String), note(String)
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
    let id: String, title: String, project: String, branch: String
    var status: Status, activity = "", log: [Entry]
    var changes: [Edit]? // the whole diff, when the agent has read it from the orb

    init(id: String, title: String, project: String, branch: String, status: Status, activity: String = "", log: [Entry]) {
        self.id = id; self.title = title; self.project = project; self.branch = branch
        self.status = status; self.activity = activity; self.log = log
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

nonisolated func changedLines(_ edits: [Edit]) -> String {
    let lines = edits.flatMap { $0.diff.split(separator: "\n") }
    return "+\(lines.count { $0.hasPrefix("+") }) −\(lines.count { $0.hasPrefix("-") })"
}

nonisolated struct Snapshot: Codable, Sendable { var projects: [String], threads: [AgentThread] }

nonisolated enum Event: Codable, Sendable {
    case all(Snapshot)
    case thread(AgentThread)
    case entry(thread: String, Entry) // one new or growing entry, so streamed text stays small
}

// The app picks a new thread's id, so it can open the thread before the agent answers
nonisolated struct NewThreadRequest: Codable, Sendable { let id: String, project: String, text: String, model: String }
nonisolated struct ReplyRequest: Codable, Sendable { let text: String, model: String }
nonisolated struct AnswerRequest: Codable, Sendable { let action: String }

nonisolated enum Models {
    static let names = ["Opus 5.6", "Sonnet 5.6", "Haiku 5.5"]
    static func id(_ name: String) -> String { "claude-" + name.lowercased().replacing(" ", with: "-").replacing(".", with: "-") }
}
