import Foundation

// Owns every thread: the model loop, its orb, and what is saved on disk
actor Agent {
    struct Record: Codable {
        var thread: AgentThread
        var model: String
        var created = Date.now
        var base = "" // the commit the work started from
        var unmade = true // the orb has to be created before he can work
        var messages: [JSON] = []
        var results: [String: JSON] = [:] // answers to the tool calls in the last message, until all are in
        var queued: [String] = [] // what the user typed while he worked
    }
    struct Refusal: Error { let text: String }

    private var model: Model
    private let runtime: [String], image: String, folder: URL
    private var projects: [String: URL], names: [String]
    private var quitting = false
    private var records: [String: Record] = [:], order: [String] = [] // newest first
    private var runs: [String: Task<Void, Never>] = [:]
    private var streamed: [String: ContinuousClock.Instant] = [:]
    private var listeners: [UUID: AsyncStream<Event>.Continuation] = [:]

    init(model: Model, runtime: [String], image: String, folder: URL, projects: [URL]) throws {
        self.model = model; self.runtime = runtime; self.image = image; self.folder = folder
        names = projects.map(\.lastPathComponent)
        self.projects = Dictionary(uniqueKeysWithValues: zip(names, projects))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        for file in files {
            var record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: file))
            if record.thread.isBusy {
                record.thread.status = .asleep; record.thread.activity = ""
                record.thread.log.append(Entry(.note("The agent restarted, so he stopped here.")))
                let orb = Orb(runtime: runtime, image: image, name: "dominion-\(record.thread.id)")
                Task { await orb.sleep() }
            }
            records[record.thread.id] = record
        }
        order = records.values.sorted { $0.created > $1.created }.map(\.thread.id)
    }

    // Takes a new key or list of projects without interrupting anyone
    func use(key: String, projects: [URL]) {
        model.key = key
        names = projects.map(\.lastPathComponent)
        self.projects = Dictionary(uniqueKeysWithValues: zip(names, projects))
        for listener in listeners.values { listener.yield(.all(snapshot())) }
    }
    // Puts every orb to sleep, so none keeps running after the agent
    func quit() async {
        quitting = true
        for run in runs.values { run.cancel() }
        for run in runs.values { await run.value }
    }

    // MARK: What the app calls

    func events() -> AsyncStream<Event> {
        let id = UUID()
        let (stream, listener) = AsyncStream<Event>.makeStream()
        listener.yield(.all(snapshot()))
        listeners[id] = listener
        listener.onTermination = { _ in Task { await self.drop(id) } }
        return stream
    }
    func snapshot() -> Snapshot { Snapshot(projects: names, threads: order.compactMap { records[$0]?.thread }) }

    func start(_ request: NewThreadRequest) throws {
        guard projects[request.project] != nil else { throw Refusal(text: "There is no project called \(request.project).") }
        guard let id = UUID(uuidString: request.id)?.uuidString.lowercased(), id == request.id, records[id] == nil else { throw Refusal(text: "That thread id cannot be used.") }
        let slug = request.text.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.prefix(5).joined(separator: "-")
        let thread = AgentThread(id: id, title: AgentThread.title(request.text), project: request.project,
                                 branch: "dominion/\(slug.isEmpty ? "thread" : slug.prefix(40).description)-\(id.prefix(4))", status: .waking, activity: "Starting the orb", log: [Entry(.user(request.text))])
        records[id] = Record(thread: thread, model: request.model, messages: [user([text(request.text)])])
        order.insert(id, at: 0)
        publish(id)
        run(id)
    }

    func reply(_ id: String, _ request: ReplyRequest) throws {
        guard var record = records[id] else { throw Refusal(text: "That thread does not exist.") }
        guard record.thread.status != .lost else { throw Refusal(text: "Start a new orb first.") }
        record.model = request.model
        record.thread.settle("You replied instead")
        record.thread.log.append(Entry(.user(request.text)))
        if record.thread.isBusy {
            record.queued.append(request.text)
            records[id] = record
            return publish(id)
        }
        close(&record, answer: "The user typed a reply instead.", adding: [request.text])
        records[id] = record
        run(id)
    }

    func answer(_ id: String, _ action: String) async throws {
        guard var record = records[id], !record.thread.isBusy else { throw Refusal(text: "He is already working.") }
        switch action {
        case "keep":
            let branch = record.thread.branch
            let note = try await keep(record)
            change(id) { thread in
                if case .done(let title, _)? = thread.log.last?.kind { thread.log[thread.log.count - 1].kind = .done(title: title, next: []) }
                thread.log.append(Entry(.done(title: "The work is in your repository.", next: [])))
                thread.log.insert(Entry(.tool(verb: "Added", target: branch, result: note)), at: thread.log.count - 1)
            }
            return
        case "retry":
            record.thread.settle("You asked him to try again")
            close(&record, answer: "")
        case "restore":
            record.thread.settle("You started a new orb")
            close(&record, answer: "", adding: ["The orb broke and was replaced. Its files are back to the last saved copy, so check what is missing."])
            record.unmade = true
        default: // one of the options he offered
            guard case .question(let question)? = record.thread.log.last?.kind, question.outcome == nil,
                  let choice = question.actions.first(where: { $0.id == action }) else { throw Refusal(text: "That question was already answered.") }
            record.thread.settle("You chose “\(choice.label)”")
            close(&record, answer: choice.label)
        }
        records[id] = record
        run(id)
    }

    func stop(_ id: String) { runs[id]?.cancel() }

    // MARK: The loop

    private func run(_ id: String) {
        change(id) { $0.status = .waking; $0.activity = "Starting the orb" }
        let before = runs[id]
        runs[id] = Task {
            await before?.value // the last run may still be putting its orb to sleep
            do { try await work(id) }
            catch {
                if Task.isCancelled || error is CancellationError {
                    change(id) { $0.status = .asleep; $0.activity = ""; $0.log.append(Entry(.note(quitting ? "The agent quit, so he stopped here." : "You stopped him."))) }
                } else { fail(id, error as? Failure ?? Failure(title: "Something went wrong.", detail: "\(error)")) }
            }
            // Not a child of the cancelled task, so a stopped thread still stops its orb
            await Task { await self.orb(id).sleep() }.value
        }
    }

    private func fail(_ id: String, _ failure: Failure) {
        change(id) { thread in
            thread.activity = ""
            thread.status = failure.lost ? .lost : .stuck
            let saved = (try? FileManager.default.attributesOfItem(atPath: bundle(id).path)[.modificationDate]) as? Date
            let copy = saved.map { "The last saved copy is from \($0.formatted(date: .abbreviated, time: .shortened)). Anything after that is gone, and this conversation is safe." }
                ?? "Nothing was saved from it yet, so he starts over from your repository. This conversation is safe."
            thread.log.append(Entry(.question(Question(status: thread.status, title: failure.title, detail: failure.lost ? copy : failure.detail,
                                                       actions: [failure.lost ? Action(id: "restore", label: "Start a new orb") : Action(id: "retry", label: "Try again")]))))
        }
    }

    private func work(_ id: String) async throws {
        let orb = orb(id)
        try await prepare(id, orb)
        change(id) { $0.status = .working; $0.activity = "Thinking" }

        for _ in 0..<200 {
            guard let record = records[id] else { return }
            var said = Entry(.say(""))
            let (blocks, stop) = try await model.reply(to: record.messages, model: record.model, system: instructions, tools: tools) { [said] text in await self.stream(id, said, text) }
            try Task.checkCancellation()
            if stop == "refusal" { throw Failure(title: "The model declined this request.", detail: "Try wording it another way.") }

            // Several text blocks can come back. They read as one message.
            let words = blocks.filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { said.kind = .say(words); show(id, said) }
            let calls = blocks.filter { $0["type"]?.string == "tool_use" }
            if !blocks.isEmpty { records[id]?.messages.append(["role": "assistant", "content": .array(blocks)]) }

            if calls.isEmpty {
                if stop == "max_tokens" { throw Failure(title: "His reply was cut off.", detail: "It reached the model’s length limit.") }
                if let queued = records[id]?.queued, !queued.isEmpty {
                    records[id]?.messages.append(user(queued.map(text))); records[id]?.queued = []
                    continue
                }
                return try await finish(id, orb, said, words)
            }

            var question: JSON?
            for call in calls {
                guard let key = call["id"]?.string, let name = call["name"]?.string else { continue }
                let input = call["input"] ?? [:]
                if name == "ask", question == nil, !(input["options"]?.array ?? []).isEmpty { question = input; continue }
                if name == "ask" { records[id]?.results[key] = result(key, "Ask one question at a time, with options.", failed: true); continue }
                change(id) { $0.activity = name == "shell" ? "Running \(AgentThread.title(input["command"]?.string ?? "a command"))" : name == "read" ? "Reading \(input["path"]?.string ?? "")" : "Editing \(input["path"]?.string ?? "")" }
                let used = try await orb.use(name, input)
                if used.failed { try await orb.wake() } // tells a failed command from an orb that died under it
                records[id]?.results[key] = result(key, used.text, failed: used.failed)
                if let entry = used.entry { change(id) { $0.log.append(Entry(entry)) } }
            }
            if calls.contains(where: { !["read", "ask"].contains($0["name"]?.string) }) {
                // A command can remove or break the repository. The next step finds out on its own terms.
                if let changes = try? await orb.changes(since: records[id]?.base ?? "") { change(id) { $0.changes = changes } }
            }
            try Task.checkCancellation()

            if let question {
                await save(id, orb)
                return change(id) { thread in
                    thread.status = .asks; thread.activity = ""
                    let actions = (question["options"]?.array ?? []).compactMap(\.string).enumerated().map { Action(id: "option-\($0)", label: $1) }
                    thread.log.append(Entry(.question(Question(status: .asks, title: question["question"]?.string ?? "What should he do?", detail: question["detail"]?.string ?? "", actions: actions))))
                }
            }
            if var record = records[id] {
                close(&record, answer: "")
                records[id] = record
            }
            change(id) { $0.activity = "Thinking" }
        }
        throw Failure(title: "He has taken 200 steps.", detail: "He paused so a loop cannot run up your bill.")
    }

    private func prepare(_ id: String, _ orb: Orb) async throws {
        guard let record = records[id], let project = projects[record.thread.project] else { throw Failure(title: "This project is not open.", detail: "Add its folder to the agent, then try again.") }
        try await orb.startService()
        if !record.unmade { return try await orb.wake() }
        if try await !orb.hasImage() {
            change(id) { $0.activity = "Downloading the orb, about 1 GB, the first time only" }
            try await orb.pullImage()
            change(id) { $0.activity = "Starting the orb" }
        }
        func git(_ arguments: String...) async throws -> Output { try await execute(["git", "-C", project.path] + arguments) }
        let head = try await git("rev-parse", "HEAD")
        guard head.code == 0 else { throw Failure(title: "This project has no commits yet.", detail: "He works on a copy of your last commit.") }
        let name = try await git("config", "user.name").text.trimmingCharacters(in: .newlines), email = try await git("config", "user.email").text.trimmingCharacters(in: .newlines)
        let saved = try? Data(contentsOf: bundle(id)), code: Data
        if let saved { code = saved } else {
            let made = try await git("bundle", "create", "-q", "-", "HEAD")
            guard made.code == 0 else { throw Failure(title: "The project could not be copied.", detail: made.errors.lastLines) }
            code = made.data
        }
        do { try await orb.create(from: code, branch: record.thread.branch, author: (name.isEmpty ? "Dominion" : name, email.isEmpty ? "dominion@localhost" : email)) }
        catch {
            await Task { await orb.remove() }.value // half an orb would look ready next time
            throw error
        }
        if saved == nil { records[id]?.base = head.text.trimmingCharacters(in: .newlines) }
        records[id]?.unmade = false
        write(id)
    }

    private func finish(_ id: String, _ orb: Orb, _ said: Entry, _ words: String) async throws {
        let changes = try? await orb.changes(since: records[id]?.base ?? "")
        let saved = await save(id, orb)
        change(id) { thread in
            thread.status = .done; thread.activity = ""
            if let changes { thread.changes = changes }
            // His last sentence becomes the card's title instead of appearing twice
            var parts = words.components(separatedBy: "\n\n"), title = "He is done."
            if let last = parts.last, !last.isEmpty, last.count <= 120, !last.contains("\n") {
                title = last; parts.removeLast()
                if let i = thread.log.firstIndex(where: { $0.id == said.id }) {
                    if parts.isEmpty { thread.log.remove(at: i) } else { thread.log[i].kind = .say(parts.joined(separator: "\n\n")) }
                }
            }
            if !saved { thread.log.append(Entry(.note("His work could not be saved outside the orb."))) }
            thread.log.append(Entry(.done(title: title, next: saved && !thread.edits.isEmpty ? [Action(id: "keep", label: "Add branch to my repo")] : [])))
        }
    }

    @discardableResult private func save(_ id: String, _ orb: Orb) async -> Bool {
        guard let title = records[id]?.thread.title, let data = try? await orb.save(title) else { return false }
        return (try? data.write(to: bundle(id), options: .atomic)) != nil
    }

    // Brings the saved branch into the user's repository. It never touches their files or overwrites a branch that moved on.
    private func keep(_ record: Record) async throws -> String {
        guard let project = projects[record.thread.project] else { throw Refusal(text: "That project is not open.") }
        let branch = record.thread.branch
        let fetched = try await execute(["git", "-C", project.path, "-c", "transfer.fsckObjects=true", "fetch", "-q", "--no-tags", "--no-write-fetch-head", bundle(record.thread.id).path, "HEAD:refs/heads/\(branch)"])
        guard fetched.code == 0 else { throw Refusal(text: "The branch could not be added: \(fetched.errors.lastLines)") }
        return "to \(record.thread.project)"
    }

    // MARK: Messages

    private func text(_ text: String) -> JSON { ["type": "text", "text": .string(text)] }
    private func user(_ content: [JSON]) -> JSON { ["role": "user", "content": .array(content)] }
    private func result(_ id: String, _ text: String, failed: Bool = false) -> JSON { ["type": "tool_result", "tool_use_id": .string(id), "content": .string(text), "is_error": .bool(failed)] }

    // Every tool call must have a result before the next message, even one that was stopped or is still a question
    private func close(_ record: inout Record, answer: String, adding texts: [String] = []) {
        var content: [JSON] = []
        if let last = record.messages.last, last["role"]?.string == "assistant" {
            for call in last["content"]?.array ?? [] where call["type"]?.string == "tool_use" {
                guard let id = call["id"]?.string else { continue }
                content.append(record.results[id] ?? result(id, call["name"]?.string == "ask" ? answer : "Interrupted before it finished."))
            }
        }
        record.results = [:]
        content += (record.queued + texts).map(text)
        record.queued = []
        if content.isEmpty, record.messages.last?["role"]?.string == "assistant" { content = [text("Continue.")] }
        if !content.isEmpty { record.messages.append(user(content)) }
    }

    // MARK: State

    private func orb(_ id: String) -> Orb { Orb(runtime: runtime, image: image, name: "dominion-\(id)") }
    private func bundle(_ id: String) -> URL { folder.appending(path: id + ".bundle") }
    private func change(_ id: String, _ edit: (inout AgentThread) -> Void) {
        guard var record = records[id] else { return }
        edit(&record.thread)
        records[id] = record
        publish(id)
    }
    // At most 12 updates a second. The whole message follows when it is complete.
    private func stream(_ id: String, _ entry: Entry, _ text: String) {
        guard ContinuousClock.now - (streamed[id] ?? .now - .seconds(1)) > .milliseconds(80) else { return }
        streamed[id] = .now
        var entry = entry
        entry.kind = .say(text)
        show(id, entry)
    }
    private func show(_ id: String, _ entry: Entry) {
        guard let log = records[id]?.thread.log else { return }
        if let i = log.lastIndex(where: { $0.id == entry.id }) { records[id]?.thread.log[i] = entry } else { records[id]?.thread.log.append(entry) }
        for listener in listeners.values { listener.yield(.entry(thread: id, entry)) }
    }
    private func publish(_ id: String) {
        guard let thread = records[id]?.thread else { return }
        write(id)
        for listener in listeners.values { listener.yield(.thread(thread)) }
    }
    private func write(_ id: String) {
        do { try JSONEncoder().encode(records[id]).write(to: folder.appending(path: id + ".json"), options: .atomic) }
        catch { print("Could not save thread \(id): \(error)") }
    }
    private func drop(_ id: UUID) { listeners[id] = nil }
}
