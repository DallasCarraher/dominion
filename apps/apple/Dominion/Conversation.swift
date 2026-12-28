import SwiftUI

struct Conversation: View {
    let id: String, showFile: (String) -> Void
    @Environment(Service.self) private var service

    var body: some View {
        if let thread = service.thread(id) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(thread.log) { entry in
                        row(entry.kind, thread).transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .identity))
                    }
                    if thread.status == .asleep { StatusCard(status: .asleep, title: "This orb is asleep.", detail: "Its files are kept. Send a message and it wakes where it stopped.") }
                    if thread.isBusy { Text(thread.activity + "…").font(.face(.sans, 13)).foregroundStyle(Color.muted) }
                }
                .frame(maxWidth: 688, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 20).frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .background(Color.ground)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Trouble()
                    if !thread.next.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) { ForEach(thread.next, id: \.self) { action in Button(action.label) { service.answer(id, action) }.glass() } }
                        }
                        .scrollIndicators(.hidden).scrollClipDisabled()
                    }
                    Composer(mode: thread.isBusy ? .busy : .idle, send: { service.reply(id, $0, $1) }, stop: { service.stop(id) })
                }
                .frame(maxWidth: 688).padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 12).frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private func row(_ kind: Entry.Kind, _ thread: AgentThread) -> some View {
        switch kind {
        case .user(let text):
            Text(text).textSelection(.enabled).padding(.horizontal, 14).padding(.vertical, 9).background(Color.raised, in: .rect(cornerRadius: 20)).padding(.leading, 48).frame(maxWidth: .infinity, alignment: .trailing)
        case .say(let text): Text(text).font(.face(.serif, 17)).lineSpacing(5).textSelection(.enabled)
        case .note(let text): Text(text).font(.face(.sans, 13)).foregroundStyle(Color.muted)
        case .tool(let verb, let target, let result): line(verb, target, result)
        case .edit(let edit):
            Button { showFile(edit.file) } label: { line(edit.verb, edit.file, changedLines([edit])).contentShape(.rect) }.buttonStyle(.plain)
        case .question(let q):
            if let outcome = q.outcome { Settled(question: q, outcome: outcome) } else {
                StatusCard(status: q.status, title: q.title, detail: q.detail, live: true) {
                    let buttons = ForEach(q.actions, id: \.self) { action in
                        let first = action == q.actions[0]
                        Button { service.answer(id, action) } label: { Text(action.label).foregroundStyle(first ? Color.ground : .ink) }.glass(primary: first).controlSize(Metric.touch ? .regular : .large)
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
    @Environment(Service.self) private var service
    var body: some View {
        if let problem = service.problem {
            HStack(spacing: 12) {
                Text(problem.text).font(.face(.sans, 14)).frame(maxWidth: .infinity, alignment: .leading)
                if let retry = problem.retry { Button("Try again", action: retry).glass() }
                Button("Dismiss", systemImage: "xmark") { service.problem = nil }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.muted).padding(6)
            }
            .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8).background(Color.card, in: .rect(cornerRadius: Metric.card)).overlay { RoundedRectangle(cornerRadius: Metric.card).strokeBorder(Color.rose) }
        } else if service.offline {
            Text("Your Mac is not answering. Reconnecting…").font(.face(.sans, 13)).foregroundStyle(Color.muted)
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
        HStack(spacing: 0) {
            Art.image(status.art).resizable().scaledToFit().frame(maxHeight: 116).padding(.horizontal, 6).padding(.vertical, 10)
                .frame(width: Metric.touch ? 96 : 120).frame(minHeight: 136, maxHeight: .infinity, alignment: .bottom).background(Plate(color: status.plate))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.face(.serifMedium, 18))
                Text(detail).font(.face(.sans, 14)).foregroundStyle(Color.muted)
                actions
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.card).clipShape(.rect(cornerRadius: Metric.card))
        .overlay { if live { RoundedRectangle(cornerRadius: Metric.card).strokeBorder(status == .asks ? Color.copper : .rose) } }
    }
}

struct NewThread: View {
    @State var project: String
    let opened: (String) -> Void
    @Environment(Service.self) private var service

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Art.image("wake").resizable().scaledToFit().frame(maxHeight: 240).padding(16).frame(maxWidth: 384).background(Plate(color: Status.waking.plate)).clipShape(.rect(cornerRadius: 28)).accessibilityHidden(true)
            Text("What should he work on?").font(.face(.serif, 30)).tracking(-0.6).multilineTextAlignment(.center)
            Menu {
                Picker("Project", selection: $project) { ForEach(service.projects, id: \.self, content: Text.init) }.pickerStyle(.inline)
            } label: { HStack { Text(project); Image(systemName: "chevron.down").font(.system(size: 11)) } }
                .menuStyle(.button).glass().buttonBorderShape(.capsule).controlSize(Metric.touch ? .regular : .large).menuIndicator(.hidden).fixedSize().accessibilityLabel("Project, \(project)")
            Spacer(minLength: 0)
            Trouble()
            Composer(mode: .new, send: { opened(service.create(project, $0, $1)) }, stop: {})
        }
        .frame(maxWidth: 688).padding(.horizontal, 16).padding(.bottom, 12).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.ground)
    }
}

struct Composer: View {
    enum Mode { case new, busy, idle }
    let mode: Mode, send: (String, String) -> Void, stop: () -> Void
    @State private var text = ""
    @AppStorage("model") private var model = Models.names[0]
    @FocusState private var focused: Bool
    private var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Message", text: $text, prompt: Text(mode == .new ? "Describe a task" : mode == .busy ? "Add something while he works" : "Reply").foregroundStyle(Color.muted), axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...7).focused($focused).tint(.copper).padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 4)
                .onKeyPress(keys: [.return], phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    if !typed.isEmpty { submit() }
                    return .handled
                }
                .accessibilityIdentifier("message")
            HStack {
                Menu {
                    Picker("Model", selection: $model) { ForEach(Models.names, id: \.self, content: Text.init) }.pickerStyle(.inline)
                } label: { HStack(spacing: 6) { Text(model); Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)) }.font(.face(.sans, 13)).foregroundStyle(Color.muted).frame(minHeight: Metric.touch ? 44 : 28).contentShape(.rect) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("Model, \(model)")
                Spacer()
                // A filled circle, since glass on glass blurs together
                Button(action: submit) { Image(systemName: stops ? "stop.fill" : "arrow.up").font(.system(size: Metric.touch ? 16 : 13, weight: .bold)).foregroundStyle(ready ? Color.ground : .muted).frame(width: Metric.touch ? 20 : 14, height: Metric.touch ? 20 : 14) }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.circle).tint(typed.isEmpty ? (stops ? .ink : .raised) : .copper)
                    .accessibilityLabel(stops ? "Stop" : mode == .new ? "Start" : "Send")
            }
            .padding(.leading, 18).padding([.trailing, .bottom], 8)
        }
        .contentShape(.rect).onTapGesture { focused = true }
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26))
        #if os(macOS)
        .onAppear { if mode == .new { focused = true } } // a phone would cover the wizard with its keyboard
        #endif
    }
    private var stops: Bool { mode == .busy && typed.isEmpty }
    private var ready: Bool { stops || !typed.isEmpty }
    private func submit() {
        if typed.isEmpty { if mode == .busy { stop() }; return }
        let message = typed
        text = ""; focused = false; send(message, model)
    }
}

struct Details: View {
    let id: String, close: (() -> Void)?
    @Environment(Service.self) private var service
    @State private var tab = "Changes"

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Show", selection: $tab) { ForEach(["Changes", "Orb"], id: \.self, content: Text.init) }.pickerStyle(.segmented).labelsHidden().tint(.edge)
                if let close { Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly).glass().buttonBorderShape(.circle) }
            }
            .padding(.horizontal, 16).padding(.top, close == nil ? 10 : 22).padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let thread = service.thread(id) { if tab == "Orb" { facts(thread) } else { changes(thread) } }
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
            ForEach([("Status", thread.status.name), ("Power", thread.status == .lost ? "Gone" : thread.isBusy ? "On" : "Off, files kept"), ("Project", thread.project), ("Branch", thread.branch)], id: \.0) { name, value in
                HStack { Text(name).foregroundStyle(Color.muted).frame(width: 90, alignment: .leading); Text(value); Spacer() }.padding(.vertical, 10).overlay(alignment: .bottom) { Color.rule.frame(height: 1) }
            }
        }
    }
}
