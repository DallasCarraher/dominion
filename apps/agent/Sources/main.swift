import Foundation
import Hummingbird

let usage = """
    Usage: dominion-agent [--host 127.0.0.1] [--port 4242] <project folder>...
           dominion-agent --cloud [--port 8080]   on Fly.io, with accounts and projects added from the app

    ANTHROPIC_API_KEY   one of these three is required, unless your Claude Code is signed in with a plan
    OPENAI_API_KEY
    OPENROUTER_API_KEY
    SPRITES_TOKEN       runs orbs as Sprites on Fly.io instead of in containers
    DOMINION_CLAUDE     where Claude Code is, if not in a usual place
    DOMINION_IMAGE      the image orbs start from (default docker.io/library/node:24)
    DOMINION_CONTAINER  the container command (default "container"; "docker container" also works)
    """
func say(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) } // print holds text back when the output is a file
func quit(_ message: String) -> Never { say(message); _exit(1) } // exit waits forever for a thread that is reading standard input

let cloud = CommandLine.arguments.contains("--cloud")
var host = cloud ? "0.0.0.0" : "127.0.0.1", port = cloud ? 8080 : 4242, projects: [URL] = []
let managed = CommandLine.arguments.contains("--app") // the Mac app runs the agent this way, and sends a Setup on standard input
var words = CommandLine.arguments.dropFirst()
while let word = words.popFirst() {
    switch word {
    case "--host":
        guard let value = words.popFirst() else { quit(usage) }
        host = value
    case "--port":
        guard let value = words.popFirst().flatMap(Int.init) else { quit(usage) }
        port = value
    case "--app", "--cloud": break
    case _ where word.hasPrefix("-"): quit(usage)
    default: projects.append(URL(filePath: word).standardizedFileURL)
    }
}
let environment = ProcessInfo.processInfo.environment
nonisolated func nextSetup() -> (keys: [Account: String], projects: [URL])? {
    guard let line = readLine(), let setup = try? JSONDecoder().decode(Setup.self, from: Data(line.utf8)) else { return nil }
    return (setup.keys, setup.projects.map { URL(filePath: $0) })
}
var keys = [Account.anthropic: "ANTHROPIC_API_KEY", .openai: "OPENAI_API_KEY", .openrouter: "OPENROUTER_API_KEY"].compactMapValues { environment[$0] }.filter { !$1.isEmpty }
if managed {
    guard let setup = nextSetup() else { quit("The app sent no setup.") }
    (keys, projects) = setup
}
guard cloud || !projects.isEmpty else { quit(usage) }
if !managed, !cloud, (try? await ClaudeCode.check()) != nil { keys[.claude] = "on" }
guard managed || cloud || !keys.isEmpty else { quit("Set ANTHROPIC_API_KEY, OPENAI_API_KEY or OPENROUTER_API_KEY first.\n\n" + usage) }
for project in projects where !managed && !FileManager.default.fileExists(atPath: project.appending(path: ".git").path) { quit("\(project.path) is not a Git repository.") }
if Set(projects.map(\.lastPathComponent)).count != projects.count { quit("Two projects have the same folder name.") }

// Only this user can read the folder, because it holds the access code and every conversation
let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Dominion")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
// Two agents would work on the same threads, and the last one may still be putting its orbs to sleep
let lock = open(folder.appending(path: "lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
let patience = ContinuousClock.now + .seconds(10)
while flock(lock, LOCK_EX | LOCK_NB) != 0 {
    if ContinuousClock.now > patience { quit("Another Dominion agent is running here.") }
    try await Task.sleep(for: .milliseconds(250))
}
let codeFile = folder.appending(path: "code")
let code: String
if let saved = try? String(contentsOf: codeFile, encoding: .utf8), !saved.isEmpty { code = saved } else {
    let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
    var random = SystemRandomNumberGenerator()
    code = (0..<4).map { _ in String((0..<5).map { _ in letters.randomElement(using: &random)! }) }.joined(separator: "-")
    try code.write(to: codeFile, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: codeFile.path)
}

let vault = cloud ? Vault(folder: folder) : nil
if let vault {
    keys = vault.accounts
    projects = ((try? FileManager.default.contentsOfDirectory(at: folder.appending(path: "projects"), includingPropertiesForKeys: nil)) ?? []).filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
}
let agent = try Agent(
    model: Model(keys: keys),
    machine: environment["SPRITES_TOKEN"].map { .fly(Sprites(token: $0)) } ?? .local((environment["DOMINION_CONTAINER"] ?? "container").split(separator: " ").map(String.init)),
    image: environment["DOMINION_IMAGE"] ?? "docker.io/library/node:24",
    folder: folder, address: "http://\(host):\(port)", projects: projects, vault: vault,
    tell: { change in if managed { say(String(decoding: (try? JSONEncoder().encode(change)) ?? Data(), as: UTF8.self)) } }) // the app keeps it in the keychain

// Attached files arrive inside the request, so it can be larger than usual
struct Context: RequestContext {
    var coreContext: CoreRequestContextStorage
    init(source: ApplicationRequestContextSource) { coreContext = .init(source: source) }
    var maxUploadSize: Int { 64 << 20 }
}
struct Guard: RouterMiddleware {
    let code: String
    func handle(_ request: Request, context: Context, next: (Request, Context) async throws -> Response) async throws -> Response {
        if request.uri.path.hasPrefix("/tools/") { return try await next(request, context) } // has a secret of its own
        let given = Array((request.headers[.authorization] ?? "").utf8), wanted = Array("Bearer \(code)".utf8)
        guard given.count == wanted.count, zip(given, wanted).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0 else { throw HTTPError(.unauthorized, message: "Wrong code") }
        do { return try await next(request, context) }
        catch let refusal as Agent.Refusal { throw HTTPError(.conflict, message: refusal.text) }
        catch let rejected as Account.Rejected { throw HTTPError(.conflict, message: rejected.localizedDescription) }
    }
}

func routes() -> Router<Context> {
    let router = Router(context: Context.self)
    router.add(middleware: Guard(code: code))
    router.get("events") { _, _ in
        let events = await agent.events()
        return Response(status: .ok, headers: [.contentType: "text/event-stream", .cacheControl: "no-store"], body: ResponseBody { writer in
            // A quiet line now and then keeps the connection open, and ends it here when the app has gone
            let lines = AsyncStream<String> { lines in
                let beat = Task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(15)); lines.yield(": still here\n\n") } }
                let feed = Task {
                    for await event in events { lines.yield("data: \(String(decoding: (try? JSONEncoder().encode(event)) ?? Data(), as: UTF8.self))\n\n") }
                    lines.finish()
                }
                lines.onTermination = { _ in beat.cancel(); feed.cancel() }
            }
            for await line in lines { try await writer.write(ByteBuffer(string: line)) }
            try await writer.finish(nil)
        })
    }
    router.post("threads") { request, context in
        try await agent.start(request.decode(as: NewThreadRequest.self, context: context))
        return HTTPResponse.Status.accepted
    }
    router.post("threads/:id/replies") { request, context in
        try await agent.reply(context.parameters.require("id"), request.decode(as: ReplyRequest.self, context: context))
        return HTTPResponse.Status.accepted
    }
    router.post("threads/:id/edits") { request, context in
        try await agent.edit(context.parameters.require("id"), request.decode(as: EditRequest.self, context: context))
        return HTTPResponse.Status.accepted
    }
    router.post("threads/:id/chores") { request, context in
        let asked = try await request.decode(as: ChoreRequest.self, context: context)
        try await agent.start(asked.chore, in: context.parameters.require("id"), archive: asked.archive)
        return HTTPResponse.Status.accepted
    }
    router.get("threads/:id/files/:name") { _, context in
        guard let data = await agent.file(try context.parameters.require("name"), in: try context.parameters.require("id")) else { throw HTTPError(.notFound) }
        return ByteBuffer(bytes: data)
    }
    router.post("github") { request, context in
        try await agent.connect(github: request.decode(as: GitHubRequest.self, context: context).token)
        return HTTPResponse.Status.accepted
    }
    router.get("repositories") { _, _ in Response(status: .ok, headers: [.contentType: "application/json"], body: .init(byteBuffer: ByteBuffer(bytes: try JSONEncoder().encode(await agent.repositories())))) }
    router.post("projects") { request, context in
        try await agent.change(request.decode(as: ProjectRequest.self, context: context))
        return HTTPResponse.Status.accepted
    }
    router.post("accounts") { request, context in
        let change = try await request.decode(as: AccountRequest.self, context: context), old = await agent.key(for: change.account)
        // Claude Code would need the user to sign in on the Sprite itself
        if cloud, change.account == .claude, change.key != nil { throw Agent.Refusal(text: "A Claude plan works only on your Mac for now. On Fly.io, use an API key or OpenRouter for Claude.") }
        if let key = change.key { try await change.account.check(key) }
        await agent.use(change.key, for: change.account)
        if change.key == nil, change.account == .chatgpt { try await old.flatMap(ChatGPT.init)?.revoke() }
        return HTTPResponse.Status.accepted
    }
    router.post("tools/:id") { request, context in
        let id = try context.parameters.require("id"), secret = String((request.headers[.authorization] ?? "").dropFirst(7))
        guard await agent.runs(id, secret) else { throw HTTPError(.unauthorized) }
        let call = try await request.decode(as: JSON.self, context: context)
        guard let answer = await ToolServer.answer(call, use: { await agent.use($0, $1, in: id, secret: secret) }) else { return Response(status: .accepted) }
        return Response(status: .ok, headers: [.contentType: "application/json"], body: .init(byteBuffer: ByteBuffer(bytes: try JSONEncoder().encode(answer))))
    }
    router.post("threads/:id/answers") { request, context in
        try await agent.answer(context.parameters.require("id"), request.decode(as: AnswerRequest.self, context: context).action)
        return HTTPResponse.Status.accepted
    }
    router.post("threads/:id/stop") { _, context in
        await agent.stop(try context.parameters.require("id"))
        return HTTPResponse.Status.accepted
    }
    return router
}
func serve(_ host: String) async throws {
    // a graceful stop would wait for every open app
    try await Application(router: routes(), configuration: .init(address: .hostname(host, port: port))).runService(gracefulShutdownSignals: [])
}

if managed {
    Thread.detachNewThread {
        while let setup = nextSetup() { Task { await agent.use(keys: setup.keys, projects: setup.projects) } }
        Task { await agent.quit(); exit(0) } // the app has gone
    }
    Task { // Tailscale can come up after the agent does
        while true {
            if let address = tailscaleAddress() { try? await serve(address) }
            try? await Task.sleep(for: .seconds(3))
        }
    }
    try? await serve(host)
    quit("Another program is using port \(port) on this Mac.")
}
say("Dominion is ready at http://\(host):\(port)" + (cloud ? "" : "\nCode: \(code)")) // Fly.io keeps what a service prints
if !cloud, host != "127.0.0.1" { say("Anyone on this network who has the code can use the agent, and plain HTTP does not hide it. Tailscale does.") }
try await serve(host)
