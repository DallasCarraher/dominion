import SwiftUI

// A scripted stand-in for the agent service. Nothing here runs code or calls a model.
@Observable final class Demo: Service {
    @ObservationIgnored private var runs: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var created = 0
    @ObservationIgnored private var files: [String: [Attachment]] = [:]

    override init() {
        super.init()
        projects = ["checkout-web", "orders-api", "emails", "billing-jobs"]
        threads = Demo.examples.map { var thread = $0; thread.choice = Choice(account: .anthropic); thread.spent = [Spending(account: .anthropic, model: "Opus 5.6", read: 412_000, cached: 371_000, wrote: 9100, cost: 0.44)]; thread.context = 84_000; return thread }
        accounts = [.anthropic]
        play("cards", after: 8, [
            .edit(Edit(verb: "Edited", file: "src/payments/charge.test.ts", diff: "+test('retries a timeout once with the same key', async () => {\n+  gateway.failOnce(new GatewayTimeout())\n+  await charge(card, 4200)\n+  expect(gateway.keys()).toEqual([key, key])\n+})")),
            .tool(verb: "Ran", target: "pnpm test charge", result: "41 passed"),
            .say("Tests pass. I am checking the same path in a real browser with a card that always times out."),
            .tool(verb: "Opened", target: "/checkout?card=timeout", result: "recovered on second try"),
            .done(title: "Checkout now retries a timed-out card once.", next: [Action(id: "next", label: "Log each retry too")]),
        ])
    }

    override func create(_ project: String, _ draft: Draft, _ choice: Choice) -> String {
        created += 1
        let id = "new-\(created)"
        threads.insert(AgentThread(id: id, title: draft.title, project: project, branch: "thread-\(created)", status: .waking, choice: choice, log: draft.entries), at: 0)
        threads[0].spent = [Spending(account: choice.account, model: choice.model, read: 58_000, cached: 41_000, wrote: 2300, cost: choice.account.isPlan ? 0 : 0.12)]; threads[0].context = 21_000
        files[id] = draft.files
        wake(id, [.say("I have the repo open. First I am finding where this happens."), .tool(verb: "Searched", target: "src/", result: "3 likely files"),
                  .edit(Edit(verb: "Edited", file: "src/index.ts", diff: "-// TODO\n+start()")), .tool(verb: "Ran", target: "pnpm test", result: "all passed"), Self.finish("Finished, and the tests pass.")])
        return id
    }

    override func connect(_ account: Account, _ key: String?) async throws {
        try await Task.sleep(for: .seconds(0.6))
        accounts = Account.allCases.filter { $0 == account ? key != nil : accounts.contains($0) }
    }
    override func file(_ name: String, in id: String) async -> Data? { files[id]?.first { $0.name == name }?.data }
    override func edit(_ id: String, _ edit: EditRequest) {
        change(id) { thread in
            if let choice = edit.choice { thread.choice = choice }
            if let title = edit.title, !title.isEmpty { thread.title = title }
            if let pinned = edit.pinned { thread.pinned = pinned }
            if let archived = edit.archived { thread.archived = archived }
        }
    }
    override func start(_ chore: Chore, in id: String, archive: Bool) {
        guard chore == .ship else { return reply(id, Draft(text: chore.name)) }
        settle(id, "You asked for something else")
        change(id) { $0.log.append(Entry(.user(archive ? "Ship then Archive" : "Ship"))); $0.shipped = nil }
        work(id, [.tool(verb: "Fetched", target: "origin", result: ""), .tool(verb: "Ran", target: "git rebase origin/HEAD && pnpm test", result: "all passed"), .tool(verb: "Pushed", target: "4e1b7c2", result: "to origin/main"), Self.finish("Your changes are on main.")]) { thread in
            thread.shipped = true
            if archive { thread.archived = true }
        }
    }

    override func reply(_ id: String, _ draft: Draft) {
        files[id, default: []] += draft.files
        settle(id, "You replied instead")
        change(id) { $0.log += draft.entries; $0.shipped = nil; $0.archived = nil }
        wake(id, [.say("Understood. I am changing that now."), .tool(verb: "Ran", target: "pnpm test", result: "all passed"), Self.finish("Updated, and the tests pass.")])
    }

    override func answer(_ id: String, _ action: Action) {
        switch action.id {
        case "no":
            settle(id, "You said not now")
            change(id) { $0.log.append(Entry(.say("I left staging alone. The migration is ready in the branch when you want it."))); $0.status = .asleep }
        case "yes":
            settle(id, "You approved this")
            work(id, [.tool(verb: "Ran", target: "migrate --env staging", result: "14,200 rows in 3.1 s"), Self.finish("Staging now reads and writes purchases.")])
        case "retry":
            settle(id, "You asked him to try again")
            work(id, [.tool(verb: "Sent", target: "receipt-es.html", result: "delivered in 0.8 s"), Self.finish("Receipts now go out in Spanish.")])
        case "restore":
            settle(id, "You started a new orb from 14:02")
            wake(id, [.say("I am back on a new orb with the copy from 14:02. I will redo the two missing edits first."), .tool(verb: "Ran", target: "pnpm import", result: "9,400 of 9,400"), Self.finish("All of last year’s invoices are in.")])
        default: reply(id, Draft(text: action.label))
        }
    }

    override func stop(_ id: String) {
        runs[id]?.cancel()
        change(id) { $0.status = .asleep; $0.activity = ""; $0.log.append(Entry(.note("You stopped him."))) }
    }

    private static func finish(_ title: String) -> Entry.Kind { .done(title: title, next: []) }
    private func change(_ id: String, _ edit: (inout AgentThread) -> Void) {
        guard let i = threads.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.message) { edit(&threads[i]) }
    }
    private func settle(_ id: String, _ outcome: String) { change(id) { $0.settle(outcome) } }
    private func work(_ id: String, _ script: [Entry.Kind], then end: @escaping (inout AgentThread) -> Void = { _ in }) {
        change(id) { $0.status = .working; $0.activity = "Working on it" }
        play(id, after: 1.5, script, then: end)
    }
    private func wake(_ id: String, _ script: [Entry.Kind]) {
        change(id) { $0.status = .waking; $0.activity = "Starting the orb" }
        play(id, after: 1.5, waking: true, script)
    }
    private func play(_ id: String, after delay: Double, waking: Bool = false, _ script: [Entry.Kind], then end: @escaping (inout AgentThread) -> Void = { _ in }) {
        runs[id]?.cancel()
        runs[id] = Task { [weak self] in
            if waking {
                try? await Task.sleep(for: .seconds(0.9))
                if Task.isCancelled { return }
                self?.change(id) { $0.status = .working; $0.activity = "Reading the code" }
            }
            for (i, kind) in script.enumerated() {
                try? await Task.sleep(for: .seconds(i == 0 ? delay : 1.5))
                if Task.isCancelled { return }
                self?.change(id) { thread in
                    thread.log.append(Entry(kind))
                    switch kind {
                    case .done: thread.status = .done; thread.activity = ""; end(&thread)
                    case .tool: thread.activity = "Reading the result"
                    default: thread.activity = "Working on it"
                    }
                }
            }
        }
    }

    private static let examples: [AgentThread] = [
        AgentThread(id: "cards", title: "Retry failed card payments", project: "checkout-web", branch: "retry-timeouts", status: .working, activity: "Running the card tests", log: [
            Entry(.user("Customers hit an error when a card times out. Retry once before we show it.")),
            Entry(.say("The timeout surfaces in one place, so one retry there covers web and mobile checkout. I reuse the same payment key, so nobody can be charged twice.")),
            Entry(.edit(Edit(verb: "Edited", file: "src/payments/charge.ts", diff: " export async function charge(card, amount) {\n-  return gateway.charge(card, amount)\n+  const key = crypto.randomUUID()\n+  try {\n+    return await gateway.charge(card, amount, { key })\n+  } catch (error) {\n+    if (!(error instanceof GatewayTimeout)) throw error\n+    return gateway.charge(card, amount, { key })\n+  }\n }"))),
        ]),
        AgentThread(id: "gift", title: "Add gift cards to checkout", project: "checkout-web", branch: "gift-cards", status: .done, log: [
            Entry(.user("Let people pay with a gift card.")),
            Entry(.edit(Edit(verb: "Edited", file: "src/checkout/methods.ts", diff: "-export const methods = ['card']\n+export const methods = ['card', 'gift-card']"))),
            Entry(.tool(verb: "Ran", target: "pnpm test checkout", result: "63 passed")),
            Entry(.done(title: "Gift cards work at checkout.", next: [Action(id: "next", label: "Allow a gift card plus a card")])),
        ]),
        AgentThread(id: "orders", title: "Rename the orders table", project: "orders-api", branch: "orders-to-purchases", status: .asks, log: [
            Entry(.user("Rename orders to purchases everywhere, without downtime.")),
            Entry(.say("I split it into two steps, so old and new code can run side by side. The first step only adds; nothing is removed until you have shipped the second.")),
            Entry(.edit(Edit(verb: "Wrote", file: "migrations/0142_purchases.sql", diff: "+create table purchases (like orders including all);\n+insert into purchases select * from orders;"))),
            Entry(.edit(Edit(verb: "Edited", file: "src/db/orders.ts", diff: "-const table = 'orders'\n+const table = 'purchases'"))),
            Entry(.question(Question(status: .asks, title: "Run migration 0142 on staging?", detail: "It copies 14,200 rows into a new table and keeps the old one. Production is not touched.", actions: [Action(id: "yes", label: "Run on staging"), Action(id: "no", label: "Not now")]))),
        ]),
        AgentThread(id: "search", title: "Trace the slow search query", project: "orders-api", branch: "slow-search", status: .working, activity: "Reading the query plan", log: [
            Entry(.user("Order search takes 4 seconds for some customers. Find out why.")),
            Entry(.tool(verb: "Ran", target: "explain analyze", result: "sequential scan on orders")),
            Entry(.say("Customers with over 50,000 orders skip the index. I am finding out why before I change anything.")),
        ]),
        AgentThread(id: "invoices", title: "Import last year’s invoices", project: "orders-api", branch: "import-invoices", status: .lost, log: [
            Entry(.user("Load the 2025 invoices into the new table.")),
            Entry(.edit(Edit(verb: "Wrote", file: "scripts/import.ts", diff: "+for (const file of await readdir('invoices/2025')) {\n+  await insertInvoice(parse(file))\n+}"))),
            Entry(.tool(verb: "Ran", target: "pnpm import", result: "stopped at 6,120 of 9,400")),
            Entry(.question(Question(status: .lost, title: "This orb broke and cannot be restarted.", detail: "Your last saved copy is from 14:02. Two edits after that are gone, and this conversation is safe.", actions: [Action(id: "restore", label: "Start a new orb from 14:02")]))),
        ]),
        AgentThread(id: "receipts", title: "Send receipts in Spanish", project: "emails", branch: "spanish-receipts", status: .stuck, log: [
            Entry(.user("Customers in Mexico should get their receipts in Spanish.")),
            Entry(.edit(Edit(verb: "Wrote", file: "src/receipts/es.json", diff: "+{\n+  \"subject\": \"Tu recibo\",\n+  \"total\": \"Total pagado\"\n+}"))),
            Entry(.question(Question(status: .stuck, title: "The test mail server is not answering.", detail: "I tried three times over ten minutes. The translation is saved, but I cannot send a sample.", actions: [Action(id: "retry", label: "Try again")]))),
        ]),
        AgentThread(id: "node", title: "Upgrade to Node 24", project: "billing-jobs", branch: "node-24", status: .asleep, log: [
            Entry(.user("Move billing jobs to Node 24.")),
            Entry(.edit(Edit(verb: "Edited", file: "package.json", diff: " \"engines\": {\n-  \"node\": \"22\"\n+  \"node\": \"24\"\n }"))),
            Entry(.tool(verb: "Ran", target: "pnpm test", result: "318 passed")),
            Entry(.done(title: "Billing jobs run on Node 24.", next: [])),
        ]),
    ]
}
