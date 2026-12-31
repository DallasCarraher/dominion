import SwiftUI

struct Conversation: View {
    let id: String, showChanges: () -> Void
    @Environment(Service.self) private var service
    #if os(iOS)
    @AppStorage("alwaysShowComposer") private var alwaysShown = true
    #else
    private let alwaysShown = true
    #endif
    @State private var reading = false // scrolled up, with the composer out of the way
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var draft = Draft()
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let thread = service.thread(id) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(thread.log) { entry in
                        row(entry.kind, thread).transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .identity))
                    }
                    if thread.status == .asleep { StatusCard(status: .asleep, title: "This orb is asleep.", detail: "Its files are kept. Send a message and it wakes where it stopped.") }
                    if thread.isBusy {
                        HStack(spacing: 10) { Sprite(frames: thread.status.frames); Text(thread.activity + "…").font(.face(.sans, 13)).foregroundStyle(Color.muted).lineLimit(2) }.accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: 688, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 20).frame(maxWidth: .infinity)
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height + $0.contentInsets.bottom - $0.visibleRect.maxY } action: { _, below in
                // Far apart, because hiding the composer changes the distance itself
                if below > 260, !reading { reading = true } else if below < 40, reading { reading = false }
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .background(Color.ground)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Trouble(machine: service.home(of: id))
                    if reading, !alwaysShown {
                        Button("Show composer", systemImage: "chevron.down") { withAnimation(.glide) { position.scrollTo(edge: .bottom) } }.labelStyle(.iconOnly).glass().buttonBorderShape(.circle).controlSize(.large).frame(maxWidth: .infinity)
                    } else {
                        if !thread.edits.isEmpty || !thread.next.isEmpty {
                            ScrollView(.horizontal) {
                                HStack(spacing: 8) {
                                    if !thread.edits.isEmpty { ThreadPills(thread: thread, show: showChanges) }
                                    ForEach(thread.next, id: \.self) { action in Button(action.label) { service.answer(id, action) }.glass().controlSize(.large) }
                                }
                            }
                            .scrollIndicators(.hidden).scrollClipDisabled()
                        }
                        if thread.choice?.account == .chatgpt { PlanNote() }
                        Composer(draft: $draft, mode: thread.isBusy ? .busy : .idle, send: { service.reply(id, $0) }, stop: { service.stop(id) })
                    }
                }
                .frame(maxWidth: 688).padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 12).frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private func row(_ kind: Entry.Kind, _ thread: AgentThread) -> some View {
        switch kind {
        case .user(let text):
            Text(text).textSelection(.enabled).padding(.horizontal, 14).padding(.vertical, 9).background(Color.raised, in: .rect(cornerRadius: 20)).padding(.leading, 48).frame(maxWidth: .infinity, alignment: .trailing)
        case .files(let names): Attached(names: names, id: id).frame(maxWidth: .infinity, alignment: .trailing)
        case .say(let text): Text(text).font(.face(.serif, 17)).lineSpacing(5).textSelection(.enabled)
        case .note(let text): Text(text).font(.face(.sans, 13)).foregroundStyle(Color.muted)
        case .tool(let verb, let target, let result): line(verb, target, result)
        case .edit(let edit):
            Button(action: showChanges) { line(edit.verb, edit.file, changedLines([edit])).contentShape(.rect) }.buttonStyle(.plain)
        case .question(let q):
            if let outcome = q.outcome { Settled(question: q, outcome: outcome) } else {
                StatusCard(status: q.status, title: q.title, detail: q.detail, live: true) {
                    let buttons = ForEach(q.actions, id: \.self) { action in
                        let first = action == q.actions[0]
                        Button { if action == .usage { openURL(Account.chatgpt.page) } else { service.answer(id, action) } } label: { Text(action.label).foregroundStyle(first ? Color.ground : .ink) }.glass(primary: first).controlSize(Metric.touch ? .regular : .large)
                    }
                    ViewThatFits(in: .horizontal) { HStack(spacing: 8) { buttons }; VStack(alignment: .leading, spacing: 8) { buttons } }.padding(.top, 10)
                }
            }
        case .done(let title, _):
            let files = Set(thread.edits.map(\.file)).count
            StatusCard(status: .done, title: title, detail: files == 0 ? "No files changed" : "\(files) \(files == 1 ? "file" : "files") changed, \(changedLines(thread.edits))")
        }
    }
    private func line(_ verb: String, _ target: String, _ result: String) -> some View {
        Text("\(Text(verb)) \(Text(target).font(.face(.mono, 13)).foregroundStyle(Color.ink)) \(Text(result))").font(.face(.sans, 13)).foregroundStyle(Color.muted).multilineTextAlignment(.leading)
    }
}

// Something did not reach the agent, or the connection dropped
struct Trouble: View {
    var machine: Service? // the one this screen is about, or all of them
    @Environment(Service.self) private var service
    var body: some View {
        if let problem = service.problem {
            HStack(spacing: 12) {
                Text(problem.text).font(.face(.sans, 14)).frame(maxWidth: .infinity, alignment: .leading)
                if let retry = problem.retry { Button("Try again", action: retry).glass() }
                Button("Dismiss", systemImage: "xmark") { service.problem = nil }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.muted).padding(6)
            }
            .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8).background(Color.card, in: .rect(cornerRadius: Metric.card)).overlay { RoundedRectangle(cornerRadius: Metric.card).strokeBorder(Color.rose) }
        } else if (machine ?? service).offline {
            Text("\(machine?.machine ?? service.machines.first?.machine ?? "Your Mac") is not answering. Reconnecting…").font(.face(.sans, 13)).foregroundStyle(Color.muted)
        }
    }
}

// An answered question folds down to one line, and opens to show what was asked
struct Settled: View {
    let question: Question, outcome: String
    @State private var open = false
    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            Text(question.detail).font(.face(.sans, 14)).foregroundStyle(Color.muted).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(question.title).font(.face(.serifMedium, 16)).foregroundStyle(Color.ink)
                Text(outcome).font(.face(.sans, 14)).foregroundStyle(Color.muted)
            }
            .multilineTextAlignment(.leading)
        }
        .tint(.muted).padding(.horizontal, 16).padding(.vertical, 12).background(Color.card, in: .rect(cornerRadius: Metric.card))
    }
}

struct StatusCard<Actions: View>: View {
    let status: Status, title: String, detail: String, live: Bool
    @ViewBuilder let actions: Actions
    init(status: Status, title: String, detail: String, live: Bool = false, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.status = status; self.title = title; self.detail = detail; self.live = live; self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Sprite(frames: status.frames)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.face(.serifMedium, 18))
                Text(detail).font(.face(.sans, 14)).foregroundStyle(Color.muted)
                actions
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        }
        .padding(.leading, 12).padding(.trailing, 16).padding(.vertical, 12)
        .background(Color.card).clipShape(.rect(cornerRadius: Metric.card))
        .overlay { if live { RoundedRectangle(cornerRadius: Metric.card).strokeBorder(status == .asks ? Color.copper : .rose) } }
    }
}

struct NewThread: View {
    @State var project: String
    let connect: () -> Void, opened: (String) -> Void
    @Environment(Service.self) private var service
    @AppStorage("choice") private var saved = Data()
    @AppStorage("machine") private var preferred = Machine.mac
    @State private var draft = Draft()

    // The last machine, or one that has this project and answers
    private var machine: Service {
        let able = service.machines.filter { $0.projects.contains(project) }
        return able.first { $0.kind == preferred && !$0.offline } ?? able.first { !$0.offline } ?? able.first ?? service
    }
    // The last choice, or the nearest one that a connected account can pay for
    private var choice: Choice? { ((try? JSONDecoder().decode(Choice.self, from: saved)) ?? Choice()).usable(with: machine.accounts) }

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Sprite(size: 96)
            Text("What should he work on?").font(.face(.serif, 30)).tracking(-0.6).multilineTextAlignment(.center)
            Spacer(minLength: 0)
            Trouble(machine: machine)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if project.isEmpty { Button("Choose a project", systemImage: "folder", action: connect).tint(.copper) } else { Menu {
                        Picker("Project", selection: $project) { ForEach(service.projects, id: \.self, content: Text.init) }.pickerStyle(.inline)
                    } label: { Label(project, systemImage: "folder") }.accessibilityLabel("Project, \(project)") }
                    if service.machines.count > 1 {
                        Menu {
                            ForEach(service.machines, id: \.kind) { other in
                                let has = other.projects.contains(project)
                                Toggle(isOn: Binding { other.kind == machine.kind } set: { _ in preferred = other.kind }) { Text(other.machine); if other.offline { Text("Not answering") } else if !has { Text("Does not have \(project)") } }.disabled(!has || other.offline)
                            }
                        } label: { Label(machine.machine, systemImage: machine.kind.symbol) }.accessibilityLabel("Machine, \(machine.machine)").menuOrder(.fixed)
                    }
                    if let choice {
                        Menu {
                            ModelChoices(choice: choice, accounts: machine.accounts, pick: { saved = (try? JSONEncoder().encode($0)) ?? Data() }, connect: connect)
                        } label: { Label(choice.model, systemImage: "sparkle") }.accessibilityLabel("Model, \(choice.model), \(choice.account.name), \(choice.effort.name) effort").menuOrder(.fixed)
                    } else {
                        Button("Connect a model", systemImage: "sparkle", action: connect).tint(.copper)
                    }
                }
                .font(.face(.sansMedium, 14)).lineLimit(1).menuStyle(.button).glass().buttonBorderShape(.capsule).controlSize(Metric.touch ? .regular : .large).menuIndicator(.hidden)
                if choice?.account == .chatgpt { PlanNote() }
                Composer(draft: $draft, mode: .new, blocked: choice == nil || project.isEmpty, send: { if let choice { opened(machine.create(project, $0, choice)) } }, stop: {})
            }
        }
        .frame(maxWidth: 688).padding(.horizontal, 16).padding(.bottom, 12).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.ground)
        .onChange(of: service.projects) { if project.isEmpty { project = service.projects.first ?? "" } }
    }
}

// What the user attached. The agent keeps the files, so they load when they are shown.
struct Attached: View {
    let names: [String], id: String
    @Environment(Service.self) private var service
    @State private var loaded: [String: Data] = [:]
    var body: some View {
        HStack(spacing: 8) { ForEach(names, id: \.self) { FileChip(name: $0, data: loaded[$0]) } }
            .task(id: names) {
                for name in names where ["jpg", "jpeg", "png", "gif", "webp"].contains((name as NSString).pathExtension.lowercased()) { loaded[name] = await service.file(name, in: id) }
            }
    }
}

struct Details: View {
    enum Tab: String, CaseIterable { case changes = "Changes", orb = "Orb", usage = "Usage" }
    let id: String
    @Binding var tab: Tab
    let close: (() -> Void)?
    @Environment(Service.self) private var service

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Show", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).labelsHidden().tint(.edge)
                if let close { Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly).glass().buttonBorderShape(.circle) }
            }
            .padding(.horizontal, 16).padding(.top, close == nil ? 10 : 22).padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let thread = service.thread(id) { switch tab { case .changes: changes(thread); case .orb: facts(thread); case .usage: usage(thread) } }
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func changes(_ thread: AgentThread) -> some View {
        if thread.edits.isEmpty { Text("Nothing changed yet. Files appear here as he edits them.").foregroundStyle(Color.muted) }
        ForEach(Array(thread.edits.enumerated()), id: \.offset) { _, edit in
            VStack(spacing: 0) {
                HStack { Text(edit.file).font(.face(.sansBold, 13)); Spacer(); Text(changedLines([edit])).font(.face(.sans, 13)).foregroundStyle(Color.muted) }
                    .padding(.horizontal, 12).padding(.vertical, 7).overlay(alignment: .bottom) { Color.rule.frame(height: 1) }
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(edit.diff.components(separatedBy: "\n").enumerated()), id: \.offset) { _, text in
                            Text(text).font(.face(.mono, 13)).padding(.horizontal, 12).padding(.vertical, 2)
                                .background(alignment: .leading) { (text.hasPrefix("+") ? Color.added : text.hasPrefix("-") ? .deleted : .clear).frame(width: 4000) } // past the edge, so short lines fill the row
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                }
                .scrollIndicators(.never)
                .padding(.vertical, 6)
            }
            .background(Color.ground).clipShape(.rect(cornerRadius: Metric.block)).overlay { RoundedRectangle(cornerRadius: Metric.block).strokeBorder(Color.rule) }
        }
    }
    private func facts(_ thread: AgentThread) -> some View {
        VStack(spacing: 0) {
            ForEach([("Machine", service.home(of: id).machine), ("Size", "4 GB of memory"), ("Status", thread.status.name), ("Power", thread.status == .lost ? "Gone" : thread.isBusy ? "On" : "Off, files kept"), ("Project", thread.project), ("Branch", thread.branch)], id: \.0) { name, value in
                HStack { Text(name).foregroundStyle(Color.muted).frame(width: 90, alignment: .leading); Text(value).textSelection(.enabled); Spacer(minLength: 0) }.padding(.vertical, 10).overlay(alignment: .bottom) { Color.rule.frame(height: 1) }
            }
        }
    }

    // The machine and the model apart, each with who bills for it
    private func usage(_ thread: AgentThread) -> some View {
        let spent = thread.spent ?? [], sum = spent.compactMap(\.cost).reduce(0, +), known = spent.allSatisfy { $0.cost != nil }
        return VStack(alignment: .leading, spacing: 18) {
            Text(spent.isEmpty ? "Nothing used yet" : spent.allSatisfy(\.account.isPlan) ? "Covered by your plan" : "\(known ? "About" : "At least") \(money(sum)) for this thread").font(.face(.serif, 24))
            VStack(spacing: 0) {
                let home = service.home(of: id)
                cost(home.machine, home.kind == .fly ? "Fly.io bills you while he works" : "It runs on your own machine", home.kind == .fly ? "See Fly.io" : "Free")
                ForEach(Array(spent.enumerated()), id: \.offset) { _, part in
                    Color.rule.frame(height: 1)
                    cost(part.model, part.account.bills, part.account.isPlan ? "Your plan" : part.cost.map(money) ?? "See \(part.account.company)")
                }
            }
            .background(Color.card, in: .rect(cornerRadius: Metric.card))
            if let context = thread.context {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text("Context").font(.face(.sansMedium, 15)); Spacer(); Text("\(context.formatted(.number.notation(.compactName))) of 1M tokens").foregroundStyle(Color.muted) }
                    ProgressView(value: min(Double(context) / 1_000_000, 1)).tint(.copper)
                }
            }
            if !spent.isEmpty {
                let read = spent.reduce(0) { $0 + $1.read }, cached = spent.reduce(0) { $0 + $1.cached }, wrote = spent.reduce(0) { $0 + $1.wrote }
                VStack(spacing: 0) {
                    cost("Tokens read", "\((Double(cached) / Double(max(read, 1))).formatted(.percent.precision(.fractionLength(0)))) from cache, which costs less", read.formatted())
                    Color.rule.frame(height: 1)
                    cost("Tokens written", nil, wrote.formatted())
                }
                .background(Color.card, in: .rect(cornerRadius: Metric.card))
                if !spent.allSatisfy(\.account.isPlan) { Text("Amounts use the list prices of Anthropic and OpenAI. OpenRouter reports its own.").font(.face(.sans, 13)).foregroundStyle(Color.muted) }
                if spent.contains(where: { $0.account == .chatgpt }) { Link("Manage usage in ChatGPT", destination: URL(string: "https://chatgpt.com/settings/usage")!).font(.face(.sansMedium, 15)).foregroundStyle(Color.ink) }
            }
        }
    }
    private func money(_ amount: Double) -> String { amount > 0 && amount < 0.01 ? "under $0.01" : amount.formatted(.currency(code: "USD")) }
    private func cost(_ name: String, _ detail: String?, _ value: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.face(.sansMedium, 15))
                if let detail { Text(detail).font(.face(.sans, 13)).foregroundStyle(Color.muted) }
            }
            Spacer()
            Text(value).foregroundStyle(Color.muted)
        }
        .padding(.horizontal, 16).padding(.vertical, 12).accessibilityElement(children: .combine)
    }
}
