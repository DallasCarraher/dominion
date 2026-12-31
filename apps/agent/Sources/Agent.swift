import Foundation

// Owns every thread: the model loop, its orb, and what is saved on disk
actor Agent {
    struct Record: Codable {
        var thread: AgentThread
        var model: String? // from older versions, which kept it here
        var created = Date.now
        var base = "" // the commit the work started from
        var unmade = true // the orb has to be created before he can work
        var messages: [JSON] = []
        var results: [String: JSON] = [:] // answers to the tool calls in the last message, until all are in
        var queued: [JSON] = [] // what the user sent while he worked
        var unplaced: [String]? // attached files the orb does not have yet
        var stale: Bool? // the orb needs the user's newest commit
        var kept: String? // the commit last added to the user's repository
        var session: Session? // the one Claude Code keeps for this thread
        var question: JSON? // what Claude Code asked, until it is answered
        var shipping: Shipping? // since the user pressed Ship. Only then may he push.
    }
    struct Session: Codable { let id: String; var known: Int } // how many of the messages it has seen
    struct Shipping: Codable { let archive: Bool; var pushed = false }
    struct Refusal: Error { let text: String }

    private var model: Model
    private let machine: Machine, image: String, folder: URL, address: String, host: String
    private let vault: Vault? // only when no Mac app is there to keep the accounts
    private var github: GitHub?
    private var holding: Task<Void, Never>?
    private let tell: @Sendable (AccountRequest) -> Void // tells the Mac app about an account that changed here
    private var renewal: Task<Void, any Error>?
    private var runners: [String: (secret: String, failure: Failure?)] = [:] // threads that Claude Code works on now
    private var projects: [String: URL], names: [String]
    private var quitting = false
    private var records: [String: Record] = [:], order: [String] = [] // newest first
    private var runs: [String: Task<Void, Never>] = [:]
    private var streamed: [String: ContinuousClock.Instant] = [:]
    private var listeners: [UUID: AsyncStream<Event>.Continuation] = [:]

    init(model: Model, machine: Machine, image: String, folder: URL, address: String, projects: [URL], vault: Vault? = nil, tell: @escaping @Sendable (AccountRequest) -> Void) throws {
        self.address = address; self.tell = tell; self.vault = vault; github = vault?.github; host = ChatGPT.host(in: folder)
        self.model = model; self.machine = machine; self.image = image; self.folder = folder
        names = projects.map(\.lastPathComponent)
        self.projects = Dictionary(uniqueKeysWithValues: zip(names, projects))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        for file in files {
            var record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: file))
            if record.thread.choice == nil { record.thread.choice = Choice(model: Self.name(record.model ?? "") ?? Models.names[0], account: .anthropic) }
            if record.thread.isBusy {
                record.thread.status = .asleep; record.thread.activity = ""
                record.thread.log.append(Entry(.note("The agent restarted, so he stopped here.")))
                let orb = Orb(machine: machine, image: image, name: "dominion-\(record.thread.id)")
                Task { await orb.sleep() }
            }
            records[record.thread.id] = record
        }
        order = records.values.sorted { $0.created > $1.created }.map(\.thread.id)
    }

    // Takes new keys or projects without interrupting anyone
    func use(keys: [Account: String], projects: [URL]) {
        // The app may not have saved the newest ChatGPT sign-in yet, and an older one no longer works
        let mine = chatGPT
        model.keys = keys
        if let mine, let other = chatGPT, mine.client == other.client, mine.expires > other.expires { model.keys[.chatgpt] = mine.key }
        names = projects.map(\.lastPathComponent)
        self.projects = Dictionary(uniqueKeysWithValues: zip(names, projects))
        announce()
    }
    func use(_ key: String?, for account: Account) {
        model.keys[account] = key
        try? vault?.write("accounts", JSONEncoder().encode(model.keys))
        announce(); tell(AccountRequest(account: account, key: key))
    }
    var hosted: Bool { vault != nil }
    func key(for account: Account) -> String? { model.keys[account] }
    private var chatGPT: ChatGPT? { model.keys[.chatgpt].flatMap(ChatGPT.init) }
    // A ChatGPT sign-in works for an hour. Each renewal ends the last one, so only one may run.
    private func renew() async throws {
        guard let old = chatGPT, old.expires < .now + 600 else { return }
        let task = renewal ?? Task {
            defer { renewal = nil }
            do {
                let new = try await old.renewed()
                if chatGPT?.refresh == old.refresh { use(new.key, for: .chatgpt) }
            } catch is ChatGPT.SignedOut {
                if chatGPT?.refresh == old.refresh { use(nil, for: .chatgpt) }
                throw Failure(title: "ChatGPT signed you out.", detail: "Connect your ChatGPT plan again, or choose another account from this thread’s menu.")
            } catch {
                if old.expires < .now + 30 { throw Failure(title: "OpenAI cannot be reached.", detail: "Check the internet connection.") }
            }
        }
        renewal = task
        try await task.value
    }
    // MARK: Projects from GitHub, when there is no Mac to choose folders on

    func connect(github token: String?) async throws {
        guard let vault else { throw Refusal(text: "Projects on a Mac use the Mac’s own Git.") }
        let new = if let token { try await GitHub.connect(token) } else { nil as GitHub? }
        try vault.write("github", new.map { try JSONEncoder().encode($0) })
        github = new
        announce()
    }
    func repositories() async throws -> [String] {
        guard let github else { throw Refusal(text: "Connect GitHub first.") }
        return try await github.repositories()
    }
    func change(_ request: ProjectRequest) async throws {
        guard let vault, let github else { throw Refusal(text: "Connect GitHub first.") }
        let parts = request.repository.split(separator: "/", omittingEmptySubsequences: false).map(String.init), safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.hasPrefix("-") && $0.unicodeScalars.allSatisfy(safe.contains) }) else { throw Refusal(text: "That is not a GitHub repository.") }
        let name = parts[1], place = vault.folder.appending(path: "projects/\(name)")
        if !request.add {
            guard !records.values.contains(where: { $0.thread.project == name && $0.thread.isBusy }) else { throw Refusal(text: "He is working on \(name). Stop him first.") }
            try? FileManager.default.removeItem(at: place)
            names.removeAll { $0 == name }; projects[name] = nil
            return announce()
        }
        guard projects[name] == nil else { throw Refusal(text: "There is already a project called \(name).") }
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        let new = place.deletingLastPathComponent().appending(path: ".\(name)") // no project starts with a dot
        try? FileManager.default.removeItem(at: new)
        defer { try? FileManager.default.removeItem(at: new) }
        let made = try await execute(["git", "clone", "-q", "--bare", GitHub.address(request.repository), new.path], environment: gitEnvironment)
        guard made.code == 0 else { throw Refusal(text: "\(request.repository) could not be copied from GitHub. \(made.errors.lastLines)") }
        for (key, value) in ["user.name": github.name, "user.email": github.email] { _ = try await execute(["git", "-C", new.path, "config", key, value]) }
        guard projects[name] == nil else { return } // added twice at once
        try FileManager.default.moveItem(at: new, to: place)
        names.append(name); projects[name] = place
        announce()
    }
    private var gitEnvironment: [String: String] {
        ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0"]) { $1 }.merging(github?.environment ?? [:]) { $1 } // nobody is there to type a password
    }

    // His work does not count as use of this Sprite, so without this Fly.io would suspend him once the phone goes away
    private func stayAwake() {
        guard hosted, holding == nil else { return }
        holding = Task {
            while records.values.contains(where: \.thread.isBusy) {
                _ = try? await execute(["sprite-env", "keep-awake", "--for", "3m"])
                try? await Task.sleep(for: .seconds(60))
            }
            holding = nil
        }
    }
    private func announce() { for listener in listeners.values { listener.yield(.all(snapshot())) } }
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
    func snapshot() -> Snapshot { Snapshot(projects: names, threads: order.compactMap { records[$0]?.thread }, accounts: Account.allCases.filter { model.keys[$0] != nil }, host: host, cloud: hosted ? Cloud(github: github?.login) : nil) }

    func start(_ request: NewThreadRequest) throws {
        guard projects[request.project] != nil else { throw Refusal(text: "There is no project called \(request.project).") }
        guard let id = UUID(uuidString: request.id)?.uuidString.lowercased(), id == request.id, records[id] == nil else { throw Refusal(text: "That thread id cannot be used.") }
        let choice = Choice(model: Self.name(request.model) ?? request.model, account: request.account ?? .anthropic, effort: request.effort ?? .medium)
        try check(choice)
        let slug = request.text.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.prefix(5).joined(separator: "-")
        let files = try store(request.files ?? [], for: id)
        let thread = AgentThread(id: id, title: AgentThread.title(request.text.isEmpty ? files.first ?? "New thread" : request.text), project: request.project,
                                 branch: "dominion/\(slug.isEmpty ? "thread" : slug.prefix(40).description)-\(id.prefix(4))", status: .waking, activity: "Starting the orb", choice: choice, log: Self.entries(request.text, files))
        records[id] = Record(thread: thread, messages: [user(content(request.text, files, id))], unplaced: files)
        order.insert(id, at: 0)
        publish(id)
        run(id)
    }

    func reply(_ id: String, _ request: ReplyRequest) throws {
        guard var record = records[id] else { throw Refusal(text: "That thread does not exist.") }
        guard record.thread.status != .lost else { throw Refusal(text: "Start a new orb first.") }
        record.thread.archived = nil
        record.thread.settle("You replied instead")
        let files = try store(request.files ?? [], for: id)
        record.unplaced = (record.unplaced ?? []) + files
        record.thread.log += Self.entries(request.text, files)
        if record.thread.isBusy {
            record.queued += content(request.text, files, id)
            records[id] = record
            return publish(id)
        }
        close(&record, answer: "The user typed a reply instead.", adding: content(request.text, files, id))
        records[id] = record
        run(id)
    }

    // A new model or account takes over at his next step
    func edit(_ id: String, _ request: EditRequest) throws {
        guard records[id] != nil else { throw Refusal(text: "That thread does not exist.") }
        if let choice = request.choice { try check(choice) }
        let title = request.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        change(id) { thread in
            if let choice = request.choice { thread.choice = choice }
            if !title.isEmpty { thread.title = title }
            if let pinned = request.pinned { thread.pinned = pinned }
            if let archived = request.archived { thread.archived = archived }
        }
    }
    private func check(_ choice: Choice) throws {
        guard Models.accounts(for: choice.model).contains(choice.account) else { throw Refusal(text: "\(choice.model) does not work with \(choice.account.name).") }
    }
    // Older apps send the id Anthropic uses
    private static func name(_ id: String) -> String? { Models.names.first { Models.id($0, on: .anthropic) == id } }

    func answer(_ id: String, _ action: String) async throws {
        guard var record = records[id], !record.thread.isBusy else { throw Refusal(text: "He is already working.") }
        switch action {
        case "keep": return try await ship(id, archive: false) // from older apps
        case "retry":
            record.thread.settle("You asked him to try again")
            close(&record, answer: "")
        case "restore":
            record.thread.settle("You started a new orb")
            close(&record, answer: "", adding: [text("The orb broke and was replaced. Its files are back to the last saved copy, so check what is missing.")])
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

    func stop(_ id: String) { records[id]?.shipping = nil; runs[id]?.cancel() }

    func start(_ chore: Chore, in id: String, archive: Bool) async throws {
        guard var record = records[id], !record.thread.isBusy else { throw Refusal(text: "He is already working.") }
        guard record.thread.status != .lost else { throw Refusal(text: "Start a new orb first.") }
        if chore == .ship {
            // Without a remote there is nowhere to push, so the branch goes to the user's own repository
            guard let project = projects[record.thread.project] else { throw Refusal(text: "That project is not open.") }
            if try await git(project, "remote", "get-url", "origin").code != 0 { return try await ship(id, archive: archive) }
            guard let now = records[id], !now.thread.isBusy else { throw Refusal(text: "He is already working.") }
            record = now
        }
        record.shipping = chore == .ship ? Shipping(archive: archive) : nil
        record.thread.settle("You asked for something else")
        record.thread.log.append(Entry(.user(archive ? "\(chore.name) then Archive" : chore.name)))
        if chore == .rebase { record.stale = true }
        close(&record, answer: "The user asked for something else instead.", adding: [text(chore.prompt(base: record.base))])
        records[id] = record
        run(id)
    }

    // Saves the work if he was stopped before he could, then adds the branch to the user's repository
    private func ship(_ id: String, archive: Bool) async throws {
        guard let record = records[id] else { return }
        let status = record.thread.status
        change(id) { $0.status = .working; $0.activity = "Shipping" } // so nothing else starts meanwhile
        func settle(_ edit: (inout AgentThread) -> Void) {
            change(id) { $0.status = status; $0.activity = ""; edit(&$0) }
            if let queued = records[id]?.queued, !queued.isEmpty, var record = records[id] { close(&record, answer: "The user typed a reply instead."); records[id] = record; run(id) }
        }
        do {
            await runs[id]?.value
            if status == .stuck || status == .asleep, !record.unmade {
                let orb = orb(id)
                try await orb.startService()
                try await orb.wake()
                let saved = await save(id, orb)
                await orb.sleep()
                if !saved { throw Refusal(text: "His work could not be saved outside the orb.") }
            }
            let (commit, note) = try await keep(record)
            records[id]?.kept = commit
            settle { thread in
                // A done card or an open question stays last
                let last = switch thread.log.last?.kind { case .done?, .question?: true; default: false }
                thread.log.insert(Entry(.tool(verb: "Shipped", target: thread.branch, result: note)), at: thread.log.count - (last ? 1 : 0))
                thread.shipped = true
                if archive { thread.archived = true }
            }
        } catch {
            settle { _ in }
            throw (error as? Failure).map { Refusal(text: $0.title + " " + $0.detail) } ?? error
        }
    }

    func file(_ name: String, in id: String) -> Data? {
        guard records[id] != nil, name == URL(filePath: name).lastPathComponent else { return nil }
        return try? Data(contentsOf: files(id).appending(path: name))
    }

    // MARK: The loop

    private func run(_ id: String) {
        change(id) { $0.status = .waking; $0.activity = "Starting the orb"; $0.shipped = nil }
        stayAwake()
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
                                                       actions: failure.lost ? [Action(id: "restore", label: "Start a new orb")] : (failure.limit ? [Action.usage] : []) + [Action(id: "retry", label: "Try again")]))))
        }
    }

    private func work(_ id: String) async throws {
        let orb = orb(id)
        try await prepare(id, orb)
        change(id) { $0.status = .working; $0.activity = "Thinking" }

        for _ in 0..<200 {
            try await place(id, orb)
            guard let record = records[id] else { return }
            var said = Entry(.say(""))
            let choice = record.thread.choice ?? Choice()
            if choice.account == .claude {
                let (said, words) = try await runClaudeCode(id, orb, choice)
                if let question = records[id]?.question { return await pause(id, orb, question) }
                if let queued = records[id]?.queued, !queued.isEmpty {
                    records[id]?.messages.append(user(queued)); records[id]?.queued = []
                    continue
                }
                return try await finish(id, orb, said, words)
            }
            if choice.account == .chatgpt { try await renew() }
            let (blocks, stop) = try await model.reply(to: record.messages, in: id, choice: choice, system: instructions, tools: tools,
                                                       used: { await self.spend(id, choice, $0) }, text: { [said] text in await self.stream(id, said, text) })
            try Task.checkCancellation()
            if stop == "refusal" { throw Failure(title: "The model declined this request.", detail: "Try wording it another way.") }

            // Several text blocks can come back. They read as one message.
            let words = blocks.filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { said.kind = .say(words); show(id, said) }
            let calls = blocks.filter { $0["type"]?.string == "tool_use" }
            if !blocks.isEmpty { records[id]?.messages.append(["role": "assistant", "content": .array(blocks), "claude": .bool(Models.isClaude(choice.model))]) }

            if calls.isEmpty {
                if stop == "max_tokens" { throw Failure(title: "His reply was cut off.", detail: "It reached the model’s length limit.") }
                if let queued = records[id]?.queued, !queued.isEmpty {
                    records[id]?.messages.append(user(queued)); records[id]?.queued = []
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
                let used = try await perform(name, input, id, orb)
                records[id]?.results[key] = result(key, used.text, failed: used.failed)
                if let entry = used.entry { change(id) { $0.log.append(Entry(entry)) } }
            }
            if calls.contains(where: { !["read", "ask"].contains($0["name"]?.string) }) { await compare(id, orb) }
            try Task.checkCancellation()
            if let question { return await pause(id, orb, question) }
            if var record = records[id] {
                close(&record, answer: "")
                records[id] = record
            }
            change(id) { $0.activity = "Thinking" }
        }
        throw Failure(title: "He has taken 200 steps.", detail: "He paused so a loop cannot run up your bill.")
    }

    private func perform(_ name: String, _ input: JSON, _ id: String, _ orb: Orb) async throws -> (text: String, failed: Bool, entry: Entry.Kind?) {
        let path = input["path"]?.string ?? ""
        let activity = switch name {
        case "shell": "Running \(AgentThread.title(input["command"]?.string ?? "a command"))"
        case "read": "Reading \(path)"
        case "fetch": "Fetching origin"
        case "push": "Pushing"
        default: "Editing \(path)"
        }
        change(id) { $0.activity = activity }
        if name == "fetch" || name == "push" {
            do { return try await name == "fetch" ? fetch(id, orb) : push(id, orb) }
            catch let failure as Failure { return (failure.title + "\n" + failure.detail, true, nil) }
        }
        let used = try await orb.use(name, input)
        if used.failed { try await orb.wake() } // tells a failed command from an orb that died under it
        return used
    }
    // A command can remove or break the repository. The next step finds out on its own terms.
    private func compare(_ id: String, _ orb: Orb) async {
        if let changes = try? await orb.changes(since: records[id]?.base ?? "") { change(id) { $0.changes = changes } }
    }
    private func pause(_ id: String, _ orb: Orb, _ question: JSON) async {
        await save(id, orb)
        change(id) { thread in
            thread.status = .asks; thread.activity = ""
            let actions = (question["options"]?.array ?? []).compactMap(\.string).enumerated().map { Action(id: "option-\($0)", label: $1) }
            thread.log.append(Entry(.question(Question(status: .asks, title: question["question"]?.string ?? "What should he do?", detail: question["detail"]?.string ?? "", actions: actions))))
        }
    }

    // MARK: Claude Code

    // Lets Claude Code work until it stops, and returns the last thing it said
    private func runClaudeCode(_ id: String, _ orb: Orb, _ choice: Choice) async throws -> (said: Entry, words: String) {
        guard model.keys[.claude] != nil else { throw Failure(title: "Your Claude plan is not connected.", detail: "Connect it again, or choose another account from this thread’s menu.") }
        do { try await ClaudeCode.check() } catch let rejected as Account.Rejected { throw Failure(title: "Your Claude plan cannot be used now.", detail: rejected.localizedDescription) }
        guard let record = records[id], let last = record.messages.last else { throw CancellationError() }
        // Its own session continues if nobody else has worked on the thread since
        let known = record.session.flatMap { $0.known == record.messages.count - 1 ? $0.id : nil }, session = known ?? UUID().uuidString.lowercased()
        var content = (Model.pictured(last)["content"]?.array ?? []).filter { $0["type"]?.string != "tool_result" }
        if known == nil, record.messages.count > 1 {
            let results = (last["content"]?.array ?? []).filter { $0["type"]?.string == "tool_result" }
            let story = ClaudeCode.story(of: record.messages.dropLast() + [user(results)])
            content.insert(text("This thread began before you joined. Your work so far is in /work. The conversation until now:\n\n\(story.suffix(300_000))\n\nThe newest message follows."), at: 0)
        }
        if content.isEmpty { content = [text("Continue.")] }

        let secret = UUID().uuidString
        runners[id] = (secret, nil)
        defer { if runners[id]?.secret == secret { runners[id] = nil } }
        var said = Entry(.say("")), words = ""
        do {
            try await ClaudeCode.run(content, session: session, resume: known != nil, choice: choice, folder: folder, tools: ("\(address)/tools/\(id)", secret), on: self) { update in
                switch update {
                case .text(let text):
                    if words.isEmpty { said = Entry(.say("")) }
                    words = text
                    stream(id, said, text)
                case .used(let usage):
                    if !words.isEmpty { said.kind = .say(words); show(id, said) }
                    spend(id, choice, usage)
                case .turn(let blocks, var results):
                    let missing = blocks.compactMap { $0["id"]?.string }.filter { call in !results.contains { $0["tool_use_id"]?.string == call } }
                    if !results.isEmpty { results += missing.map { result($0, "Interrupted before it finished.", failed: true) } }
                    records[id]?.messages.append(["role": "assistant", "content": .array(blocks), "claude": true])
                    if !results.isEmpty { records[id]?.messages.append(user(results)) }
                    let seen = records[id]?.messages.count ?? 0
                    records[id]?.session = Session(id: session, known: seen)
                    if !results.isEmpty { words = "" }
                    write(id)
                }
            }
        } catch is ClaudeCode.Forgotten {
            records[id]?.session = nil
            return try await runClaudeCode(id, orb, choice)
        } catch {
            throw runners[id]?.failure ?? error
        }
        if let failure = runners[id]?.failure { throw failure }
        return (said, words.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // One tool call from Claude Code. The secret says which run it belongs to.
    func use(_ name: String, _ input: JSON, in id: String, secret: String) async -> (text: String, failed: Bool) {
        guard runners[id]?.secret == secret else { return ("This run has ended.", true) }
        if name == "ask" {
            guard records[id]?.question == nil, !(input["options"]?.array ?? []).isEmpty else { return ("Ask one question at a time, with options.", true) }
            records[id]?.question = input
            return ("The user sees your question now. End your turn here without writing anything more. Their answer is the next message.", false)
        }
        let orb = orb(id)
        do {
            let used = try await perform(name, input, id, orb)
            guard runners[id]?.secret == secret else { return ("This run has ended.", true) }
            if let entry = used.entry { change(id) { $0.log.append(Entry(entry)) } }
            if name != "read" { await compare(id, orb) }
            if runners[id]?.secret == secret { change(id) { $0.activity = "Thinking" } }
            return (used.text, used.failed)
        } catch {
            let failure = error as? Failure ?? Failure(title: "Something went wrong.", detail: "\(error)")
            if runners[id]?.secret == secret { runners[id]?.failure = failure }
            return ("The orb does not answer. End your turn here.", true)
        }
    }
    func runs(_ id: String, _ secret: String) -> Bool { runners[id]?.secret == secret }

    // MARK: The remote, reached with the user's own Git on the Mac

    private func git(_ project: URL, _ arguments: String...) async throws -> Output {
        try await execute(["git", "-C", project.path] + arguments, environment: gitEnvironment)
    }
    private func fetch(_ id: String, _ orb: Orb) async throws -> (text: String, failed: Bool, entry: Entry.Kind?) {
        guard let name = records[id]?.thread.project, let project = projects[name] else { throw Failure(title: "This project is not open.", detail: "") }
        let fetched = try await git(project, "fetch", "-q", "--no-tags", "--no-write-fetch-head", "origin", "+HEAD:refs/dominion/origin")
        guard fetched.code == 0 else { throw Failure(title: "origin could not be fetched.", detail: fetched.errors.lastLines) }
        let code = try await git(project, "bundle", "create", "-q", "-", "refs/dominion/origin")
        guard code.code == 0 else { throw Failure(title: "origin could not be copied.", detail: code.errors.lastLines) }
        try await orb.fetched(code.data)
        // From here on his changes are what origin does not have
        let commit = try await git(project, "rev-parse", "refs/dominion/origin").text.trimmingCharacters(in: .newlines)
        records[id]?.base = commit
        return ("origin/HEAD is \(commit).", false, .tool(verb: "Fetched", target: "origin", result: ""))
    }
    private func push(_ id: String, _ orb: Orb) async throws -> (text: String, failed: Bool, entry: Entry.Kind?) {
        guard let record = records[id], let project = projects[record.thread.project] else { throw Failure(title: "This project is not open.", detail: "") }
        guard record.shipping != nil else { throw Failure(title: "You may push only after the user pressed Ship.", detail: "Tell them the work is ready to ship.") }
        let remote = try await git(project, "ls-remote", "--symref", "origin", "HEAD")
        guard let line = remote.text.split(separator: "\n").first(where: { $0.hasPrefix("ref: refs/heads/") }), let branch = line.dropFirst(16).split(separator: "\t").first else {
            throw Failure(title: "The default branch of origin is unknown.", detail: remote.errors.lastLines)
        }
        let file = folder.appending(path: id + ".push"), own = "refs/dominion/push-\(id)"
        defer { try? FileManager.default.removeItem(at: file) }
        try await orb.committed().write(to: file)
        let copied = try await git(project, "-c", "transfer.fsckObjects=true", "fetch", "-q", "--no-tags", "--no-write-fetch-head", file.path, "+HEAD:" + own)
        guard copied.code == 0 else { throw Failure(title: "The commits could not be read.", detail: copied.errors.lastLines) }
        guard records[id]?.shipping != nil else { throw CancellationError() } // stopped meanwhile
        // The hooks of the user's own checkout would test the wrong files
        let pushed = try await git(project, "push", "-q", "--no-verify", "origin", "\(own):refs/heads/\(branch)")
        let commit = try await git(project, "rev-parse", "--short", own).text.trimmingCharacters(in: .newlines)
        _ = try await git(project, "update-ref", "-d", own)
        guard pushed.code == 0 else { throw Failure(title: "origin did not take the push. If it is ahead, fetch and rebase.", detail: pushed.errors.lastLines) }
        records[id]?.shipping?.pushed = true
        return ("Pushed \(commit) to origin/\(branch).", false, .tool(verb: "Pushed", target: commit, result: "to origin/\(branch)"))
    }

    private func prepare(_ id: String, _ orb: Orb) async throws {
        guard let record = records[id], let project = projects[record.thread.project] else { throw Failure(title: "This project is not open.", detail: "Add it again, then try again.") }
        try await orb.startService()
        if !record.unmade {
            try await orb.wake()
            if record.stale == true { try await refresh(id, orb, project) }
            return
        }
        if try await !orb.hasImage() {
            change(id) { $0.activity = "Downloading the orb, about 1 GB, the first time only" }
            try await orb.pullImage()
            change(id) { $0.activity = "Starting the orb" }
        }
        func git(_ arguments: String...) async throws -> Output { try await execute(["git", "-C", project.path] + arguments) }
        let name = try await git("config", "user.name").text.trimmingCharacters(in: .newlines), email = try await git("config", "user.email").text.trimmingCharacters(in: .newlines)
        let latest = try await latest(of: project), saved = try? Data(contentsOf: bundle(id)), code = saved ?? latest.code
        do { try await orb.create(from: code, branch: record.thread.branch, author: (name.isEmpty ? "Dominion" : name, email.isEmpty ? "dominion@localhost" : email)) }
        catch {
            await Task { await orb.remove() }.value // half an orb would look ready next time
            throw error
        }
        if saved == nil { records[id]?.base = latest.commit; records[id]?.stale = nil }
        records[id]?.unmade = false
        records[id]?.unplaced = (try? FileManager.default.contentsOfDirectory(atPath: files(id).path)) ?? []
        write(id)
        // A saved copy may lack the commit his changes are measured from
        if saved != nil { try await refresh(id, orb, project) }
    }

    private func latest(of project: URL) async throws -> (commit: String, code: Data) {
        if hosted { // nobody commits here, so the newest commit is the one on GitHub
            let branch = try await git(project, "symbolic-ref", "HEAD").text.trimmingCharacters(in: .newlines)
            let fetched = try await git(project, "fetch", "-q", "--no-tags", "origin", "+HEAD:" + branch)
            guard fetched.code == 0 else { throw Failure(title: "GitHub did not answer for this project.", detail: fetched.errors.lastLines) }
        }
        let head = try await execute(["git", "-C", project.path, "rev-parse", "HEAD"])
        guard head.code == 0 else { throw Failure(title: "This project has no commits yet.", detail: "He works on a copy of your last commit.") }
        let made = try await execute(["git", "-C", project.path, "bundle", "create", "-q", "-", "HEAD"])
        guard made.code == 0 else { throw Failure(title: "The project could not be copied.", detail: made.errors.lastLines) }
        return (head.text.trimmingCharacters(in: .newlines), made.data)
    }
    private func refresh(_ id: String, _ orb: Orb, _ project: URL) async throws {
        let latest = try await latest(of: project)
        try await orb.refresh(from: latest.code)
        records[id]?.base = latest.commit
        records[id]?.stale = nil
        write(id)
    }
    // Copies attached files in, also ones that came while he worked
    private func place(_ id: String, _ orb: Orb) async throws {
        while let name = records[id]?.unplaced?.first {
            if let data = file(name, in: id) { try await orb.attach(name, data) }
            records[id]?.unplaced?.removeAll { $0 == name }
        }
    }

    private func finish(_ id: String, _ orb: Orb, _ said: Entry, _ words: String) async throws {
        let changes = try? await orb.changes(since: records[id]?.base ?? "")
        let saved = await save(id, orb), shipping = records[id]?.shipping
        records[id]?.shipping = nil
        change(id) { thread in
            thread.status = .done; thread.activity = ""
            if let shipping, shipping.pushed {
                thread.shipped = true
                if shipping.archive { thread.archived = true }
            }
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
            thread.log.append(Entry(.done(title: title, next: [])))
        }
    }

    @discardableResult private func save(_ id: String, _ orb: Orb) async -> Bool {
        guard let title = records[id]?.thread.title, let data = try? await orb.save(title) else { return false }
        return (try? data.write(to: bundle(id), options: .atomic)) != nil
    }

    // Brings the saved branch into the user's repository. It never touches their files, and replaces a branch only if it is
    // still where he left it, since a rebase or restack rewrites his commits.
    private func keep(_ record: Record) async throws -> (commit: String, note: String) {
        guard let project = projects[record.thread.project] else { throw Refusal(text: "That project is not open.") }
        let branch = "refs/heads/\(record.thread.branch)"
        func tip() async throws -> String { try await execute(["git", "-C", project.path, "rev-parse", "-q", "--verify", branch]).text.trimmingCharacters(in: .newlines) }
        let now = try await tip(), own = !now.isEmpty && now == record.kept
        let fetched = try await execute(["git", "-C", project.path, "-c", "transfer.fsckObjects=true", "fetch", "-q", "--no-tags", "--no-write-fetch-head", bundle(record.thread.id).path, (own ? "+" : "") + "HEAD:" + branch])
        guard fetched.code == 0 else { throw Refusal(text: "The branch could not be added: \(fetched.errors.lastLines)") }
        return (try await tip(), "to \(record.thread.project)")
    }

    // MARK: Messages

    private func text(_ text: String) -> JSON { ["type": "text", "text": .string(text)] }
    private func user(_ content: [JSON]) -> JSON { ["role": "user", "content": .array(content)] }
    private func result(_ id: String, _ text: String, failed: Bool = false) -> JSON { ["type": "tool_result", "tool_use_id": .string(id), "content": .string(text), "is_error": .bool(failed)] }

    // Every tool call must have a result before the next message, even one that was stopped or is still a question
    private func close(_ record: inout Record, answer: String, adding blocks: [JSON] = []) {
        var content: [JSON] = []
        if let last = record.messages.last, last["role"]?.string == "assistant" {
            for call in last["content"]?.array ?? [] where call["type"]?.string == "tool_use" {
                guard let id = call["id"]?.string else { continue }
                content.append(record.results[id] ?? result(id, call["name"]?.string == "ask" ? answer : "Interrupted before it finished."))
            }
        }
        if record.question != nil { content.append(text(answer)) } // Claude Code already got a result for its call
        record.question = nil
        record.results = [:]
        content += record.queued.map { $0.string.map(text) ?? $0 } + blocks // older versions queued plain text
        record.queued = []
        if content.isEmpty, record.messages.last?["role"]?.string == "assistant" { content = [text("Continue.")] }
        if !content.isEmpty { record.messages.append(user(content)) }
    }

    // Pictures he can look at go in the message. Every file goes in the orb.
    private func content(_ words: String, _ names: [String], _ id: String) -> [JSON] {
        let types = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif", "webp": "image/webp"]
        let pictures: [JSON] = names.compactMap { name in
            let url = files(id).appending(path: name)
            guard let type = types[url.pathExtension.lowercased()], let size = try? Data(contentsOf: url).count, size < 3_700_000 else { return nil }
            return ["type": "image", "source": ["path": .string(url.path), "media_type": .string(type)]]
        }
        let note = names.isEmpty ? [] : ["Attached: " + names.map { "/attachments/" + $0 }.joined(separator: ", ")]
        return pictures + ((words.isEmpty ? [] : [words]) + note).map(text)
    }
    private static func entries(_ text: String, _ files: [String]) -> [Entry] {
        (files.isEmpty ? [] : [Entry(.files(files))]) + (text.isEmpty ? [] : [Entry(.user(text))])
    }
    // Saves attached files under names that are safe and not taken, and returns the names
    private func store(_ attachments: [Attachment], for id: String) throws -> [String] {
        if attachments.isEmpty { return [] }
        let folder = files(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try attachments.map { file in
            let safe = String(String(file.name.map { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) ? $0 : "-" }).drop { $0 == "." || $0 == "-" }.suffix(80))
            var name = safe.isEmpty ? "file" : safe, n = 1
            while FileManager.default.fileExists(atPath: folder.appending(path: name).path) { n += 1; name = "\(n)-\(safe)" }
            try file.data.write(to: folder.appending(path: name))
            return name
        }
    }

    // MARK: State

    private func orb(_ id: String) -> Orb { Orb(machine: machine, image: image, name: "dominion-\(id)") }
    private func files(_ id: String) -> URL { folder.appending(path: id) }
    private func bundle(_ id: String) -> URL { folder.appending(path: id + ".bundle") }
    private func change(_ id: String, _ edit: (inout AgentThread) -> Void) {
        guard var record = records[id] else { return }
        edit(&record.thread)
        records[id] = record
        publish(id)
    }
    // Adds one request to what the thread has used, on the account that paid for it
    private func spend(_ id: String, _ choice: Choice, _ usage: JSON) {
        func tokens(_ field: String) -> Int { Int(usage[field]?.number ?? 0) }
        let cached = tokens("cache_read_input_tokens"), stored = tokens("cache_creation_input_tokens"), fresh = tokens("input_tokens"), wrote = tokens("output_tokens")
        let read = fresh + stored + cached
        guard read + wrote > 0 else { return }
        let cost = choice.account.isPlan ? 0 : choice.account == .openrouter ? usage["cost"]?.number : Price.of(choice.model, prompt: read).map { ($0.input * (Double(fresh) + 1.25 * Double(stored)) + $0.cached * Double(cached) + $0.output * Double(wrote)) / 1_000_000 }
        change(id) { thread in
            var spent = thread.spent ?? []
            let i = spent.firstIndex { $0.account == choice.account && $0.model == choice.model } ?? spent.count
            if i == spent.count { spent.append(Spending(account: choice.account, model: choice.model)) }
            spent[i].read += read; spent[i].cached += cached; spent[i].wrote += wrote
            spent[i].cost = spent[i].cost.flatMap { sum in cost.map { sum + $0 } }
            thread.spent = spent; thread.context = read + wrote
        }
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

// The list prices of Anthropic and OpenAI in dollars per million tokens. OpenRouter reports what each request cost instead.
struct Price {
    let input: Double, output: Double, cached: Double

    static func of(_ model: String, prompt: Int) -> Price? {
        switch model {
        case "Opus 5.6": Price(input: 4, output: 20, cached: 0.2)
        case "Sonnet 5.6": Price(input: 2, output: 10, cached: 0.1)
        case "Haiku 5.5": prompt > 100_000 ? Price(input: 0.5, output: 2.5, cached: 0.05) : Price(input: 0.1, output: 0.5, cached: 0.01)
        case "GPT-6.3 Astra": prompt > 272_000 ? Price(input: 16, output: 60, cached: 0.8) : Price(input: 8, output: 40, cached: 0.4)
        case "GPT-6.2 Sol": prompt > 272_000 ? Price(input: 4, output: 15, cached: 0.2) : Price(input: 2, output: 10, cached: 0.1)
        default: nil
        }
    }
}
