import Foundation

struct Failure: Error {
    let title: String, detail: String
    var lost = false
    var limit = false // of a ChatGPT plan, which the user can look at in ChatGPT
    static let dropped = Failure(title: "The connection to the model dropped.", detail: "Nothing he saved is lost.")
}

struct Output: Sendable {
    let code: Int32, data: Data, errors: String
    var text: String { String(decoding: data, as: UTF8.self) }
}

// Runs a program on the Mac. Files stand in for pipes, so a chatty program can never block on us.
func execute(_ command: [String], input: Data? = nil, environment: [String: String]? = nil) async throws -> Output {
    let folder = FileManager.default.temporaryDirectory.appending(path: "dominion-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    func file(_ name: String, _ data: Data = Data()) throws -> URL {
        let url = folder.appending(path: name)
        try data.write(to: url)
        return url
    }
    let out = try file("out"), err = try file("err")
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.arguments = command
    if let environment { process.environment = environment }
    process.standardInput = try input.map { try FileHandle(forReadingFrom: file("in", $0)) } ?? FileHandle.nullDevice
    process.standardOutput = try FileHandle(forWritingTo: out)
    process.standardError = try FileHandle(forWritingTo: err)

    try Task.checkCancellation()
    let code: Int32 = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { done in
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { process.terminationHandler = nil; done.resume(throwing: error) }
            if Task.isCancelled, process.isRunning { process.terminate() }
        }
    } onCancel: {
        if process.isRunning { process.terminate() }
    }
    try Task.checkCancellation()
    return Output(code: code, data: try Data(contentsOf: out), errors: String(decoding: try Data(contentsOf: err), as: UTF8.self))
}

// Where orbs run
enum Machine: Sendable {
    case local([String]) // ["container"], or ["docker", "container"], which takes the same commands
    case fly(Sprites)
}

// One container or Sprite with its own copy of the repository. Nothing on the agent's machine is mounted into it, and Git there
// never runs inside a folder the agent can write to: code goes in and comes out as a Git bundle.
struct Orb: Sendable {
    let machine: Machine
    let image: String
    let name: String

    func create(from bundle: Data, branch: String, author: (name: String, email: String)) async throws {
        switch machine {
        case .local(let runtime):
            let made = try await execute(runtime + ["run", "-d", "--name", name, "--memory", "4g", image, "sleep", "infinity"])
            guard made.code == 0 else { throw Failure(title: "The orb did not start.", detail: made.errors.lastLines) }
        case .fly(let sprites):
            do { _ = try await sprites.call(.POST, "sprites", ["name": .string(name), "config": ["image_url": .string(image), "max_cpus": 4, "max_ram_gb": 4]]) }
            catch let trouble as Sprites.Trouble { throw Failure("The orb did not start.", trouble) }
        }
        try await must(#"""
            cat > /tmp/repo.bundle && git init -q /work && cd /work && git fetch -q /tmp/repo.bundle HEAD &&
            git checkout -q -b "$1" FETCH_HEAD && rm /tmp/repo.bundle && git config user.name "$2" && git config user.email "$3"
            """#, [branch, author.name, author.email], input: bundle, folder: "/", or: "The code could not be copied into the orb.")
    }

    // Apple's container service is off until something starts it, also after the Mac restarts. Docker looks after itself.
    func startService() async throws {
        guard case .local(let runtime) = machine, runtime == ["container"], try await execute(runtime + ["system", "status"]).code != 0 else { return }
        let started = try await execute(runtime + ["system", "start", "--enable-kernel-install"])
        guard started.code == 0 else { throw Failure(title: "Containers did not start on this Mac.", detail: started.errors.lastLines) }
    }
    func hasImage() async throws -> Bool {
        guard case .local(let runtime) = machine, runtime == ["container"] else { return true }
        return try await execute(runtime + ["image", "inspect", image]).code == 0
    }
    func pullImage() async throws {
        guard case .local(let runtime) = machine else { return }
        let pulled = try await execute(runtime + ["image", "pull", "--progress", "none", "--arch", "arm64", image])
        guard pulled.code == 0 else { throw Failure(title: "The orb could not be downloaded.", detail: pulled.errors.lastLines) }
    }

    // Starts a sleeping orb, and tells a missing one apart from a container service that is off
    func wake() async throws {
        guard case .local(let runtime) = machine else {
            guard try await script("true", folder: "/").code == 0 else { throw Failure(title: "The orb did not wake.", detail: "") }
            return
        }
        if try await execute(runtime + ["exec", name, "true"]).code == 0 { return }
        let started = try await execute(runtime + ["start", name])
        if started.code == 0 { return }
        let list = try await execute(runtime + ["ls", "-a"])
        guard list.code == 0 else { throw Failure(title: "Containers are not running on this Mac.", detail: "Try again to start them. If you use Docker, open it first.") }
        if !list.text.contains(name) { throw Failure(title: "This orb is gone and cannot be restarted.", detail: "", lost: true) }
        throw Failure(title: "The orb did not wake.", detail: started.errors.lastLines)
    }

    func sleep() async {
        switch machine {
        case .local(let runtime): _ = try? await execute(runtime + ["stop", "-t", "1", name])
        case .fly(let sprites): _ = try? await sprites.call(.POST, "sprites/\(name)/stop")
        }
    }
    func remove() async {
        switch machine {
        case .local(let runtime): _ = try? await execute(runtime + ["rm", "-f", name])
        case .fly(let sprites): _ = try? await sprites.call(.DELETE, "sprites/\(name)")
        }
    }

    // Arguments travel apart from the script, so a file name is never read as code
    func script(_ body: String, _ arguments: [String] = [], input: Data? = nil, folder: String = "/work") async throws -> Output {
        let command = ["bash", "-c", body, "orb"] + arguments
        switch machine {
        case .local(let runtime): return try await execute(runtime + ["exec"] + (input == nil ? [] : ["-i"]) + ["-w", folder, name] + command, input: input)
        case .fly(let sprites):
            do { return try await sprites.execute(command, on: name, folder: folder, input: input) }
            catch let trouble as Sprites.Trouble {
                if trouble.status == 404 { throw Failure(title: "This orb is gone and cannot be restarted.", detail: "", lost: true) }
                throw Failure("The orb did not answer.", trouble)
            }
        }
    }
    @discardableResult
    func must(_ body: String, _ arguments: [String] = [], input: Data? = nil, folder: String = "/work", or title: String) async throws -> Output {
        let output = try await script(body, arguments, input: input, folder: folder)
        guard output.code == 0 else { throw Failure(title: title, detail: output.errors.lastLines) }
        return output
    }

    // Output goes through a file, so a server left running in the background does not hold the command open
    func shell(_ command: String, seconds: Int) async throws -> Output {
        let show = #"""
            size=$(wc -c <"$f")
            if [ "$size" -gt 30000 ]; then head -c 10000 "$f"; printf '\n[%s bytes left out]\n' $((size - 30000)); tail -c 20000 "$f"; else cat "$f"; fi
            rm -f "$f" "$f.code"; exit $code
            """#
        guard case .fly = machine else {
            return try await script(#"f=$(mktemp); timeout -k 5 "$1" bash -c "$2" >"$f" 2>&1 </dev/null; code=$?; "# + show, [String(seconds), command])
        }
        // Fly.io ends a request after 10 minutes, so the command runs apart from it and each request waits for 9.
        // A file name on standard error says it is not done yet.
        let wait = #"for _ in $(seq 2700); do if [ -s "$f.code" ]; then code=$(cat "$f.code"); "# + show + #"; fi; sleep 0.2; done; echo "$f" >&2"#
        var output = try await script(#"""
            f=$(mktemp); setsid bash -c 'timeout -k 5 "$1" bash -c "$2" >"$3" 2>&1 </dev/null; echo $? >"$3.new"; mv "$3.new" "$3.code"' orb "$1" "$2" "$f" >/dev/null 2>&1 </dev/null &
            """# + wait, [String(seconds), command])
        while !output.errors.isEmpty { output = try await script("f=$1; " + wait, [output.errors.trimmingCharacters(in: .newlines)]) }
        return output
    }

    func changes(since base: String) async throws -> [Edit] {
        let output = try await must(#"git add -A -N . && git -c core.quotePath=false diff --no-color --no-ext-diff "$(git merge-base HEAD "$1")""#, [base], or: "The changes could not be read.")
        return parse(diff: output.text)
    }

    // Brings in the user's newest commit without touching his work
    func refresh(from bundle: Data) async throws {
        try await must("cat > /tmp/latest.bundle && git fetch -q /tmp/latest.bundle +HEAD:refs/dominion/latest && rm /tmp/latest.bundle", input: bundle, or: "Your latest commit could not be copied into the orb.")
    }
    // What the remote has, as origin/HEAD
    func fetched(_ bundle: Data) async throws {
        try await must("cat > /tmp/origin.bundle && git fetch -q /tmp/origin.bundle +refs/dominion/origin:refs/remotes/origin/HEAD && rm /tmp/origin.bundle", input: bundle, or: "origin could not be copied into the orb.")
    }
    // The commit to push. Changes that are not in it would be left behind without a word.
    func committed() async throws -> Data {
        try await must(#"""
            [ -z "$(git status --porcelain)" ] || { echo "Some changes are not committed. Commit them, or remove what does not belong." >&2; exit 1; }
            git bundle create -q /tmp/push.bundle HEAD >&2 && cat /tmp/push.bundle && rm /tmp/push.bundle
            """#, or: "Nothing was pushed.").data
    }
    func attach(_ name: String, _ data: Data) async throws {
        try await must(#"mkdir -p /attachments && cat > "/attachments/$1""#, [name], input: data, folder: "/", or: "\(name) could not be copied into the orb.")
    }

    // Commits what is there and returns the branch as a bundle
    func save(_ message: String) async throws -> Data {
        try await must(#"""
            { git add -A && { git diff --cached --quiet || git commit -q --no-verify -m "$1"; }; } >&2 && git bundle create -q /tmp/save.bundle HEAD >&2 && cat /tmp/save.bundle
            """#, [message], or: "The work could not be saved.").data
    }
}

func parse(diff: String) -> [Edit] {
    var edits: [Edit] = [], file = "", verb = "Edited", lines: [Substring] = [], body = false
    func close() { if !file.isEmpty { edits.append(Edit(verb: verb, file: file, diff: lines.joined(separator: "\n"))) } }
    for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
        if line.hasPrefix("diff --git ") {
            close()
            file = line.range(of: " b/", options: .backwards).map { String(line[$0.upperBound...]) } ?? "file"
            verb = "Edited"; lines = []; body = false
        } else if body || line.hasPrefix("@@") {
            body = true
            if !line.hasPrefix("@@"), !line.hasPrefix("\\") { lines.append(line) } else if line.hasPrefix("@@"), !lines.isEmpty { lines.append(" ⋯") }
        } else if line.hasPrefix("new file") { verb = "Wrote" }
        else if line.hasPrefix("--- ") || line.hasPrefix("+++ ") {
            // Clearer than the header when a name has spaces. Git quotes names that hold quotes or backslashes.
            var name = line.dropFirst(4).split(separator: "\t").first.map(String.init) ?? ""
            if name.hasPrefix("\"") { name = (try? JSONDecoder().decode(String.self, from: Data(name.utf8))) ?? name }
            if name != "/dev/null" { file = String(name.dropFirst(2)) }
        }
        else if line.hasPrefix("deleted file") { verb = "Deleted" }
        else if line.hasPrefix("Binary files") { lines = [" Binary file"] }
    }
    if lines.last == "" { lines.removeLast() }
    close()
    return edits
}

extension String {
    var lastLines: String { split(separator: "\n").suffix(3).joined(separator: "\n") }
}
