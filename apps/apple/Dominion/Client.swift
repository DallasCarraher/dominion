import SwiftUI

enum Place: Hashable { case thread(String), new(String) }

// Apple's split view. A phone shows one column at a time, and the inspector becomes a sheet.
struct Client: View {
    let signOut: () -> Void
    @Environment(Service.self) private var service
    @Environment(\.horizontalSizeClass) private var width
    @State private var place: Place?
    @State private var details = false
    #if os(macOS)
    @State private var pairing = false
    @Environment(\.openSettings) private var openSettings
    #endif

    private var compact: Bool { width == .compact }
    private var current: AgentThread? { if case .thread(let id) = place { service.thread(id) } else { nil } }

    var body: some View {
        NavigationSplitView {
            ThreadList(place: $place, compact: compact)
                .navigationSplitViewColumnWidth(min: Metric.touch ? 340 : 250, ideal: Metric.touch ? 350 : 300, max: 400)
                .toolbar {
                    #if os(iOS)
                    ToolbarItem(placement: .topBarLeading) { Image("Logo").resizable().scaledToFit().frame(width: 137, height: 24).accessibilityLabel("Dominion") }.sharedBackgroundVisibility(.hidden)
                    #endif
                    #if os(macOS)
                    if hosting { ToolbarItem { Button("Connect iPhone", systemImage: "iphone") { pairing = true }.tint(.ink) } }
                    #endif
                    ToolbarItem { Menu("More", systemImage: "ellipsis") { more }.menuIndicator(.hidden).tint(.ink) }
                    ToolbarSpacer(.fixed)
                    ToolbarItem { Button("New thread", systemImage: "plus") { place = .new(current?.project ?? service.projects.first ?? "") }.keyboardShortcut("n").tint(.ink) }
                }
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        } detail: {
            NavigationStack {
                Group {
                    switch place {
                    case .thread(let id): Conversation(id: id) { _ in details = true }.id(id)
                    case .new(let project): NewThread(project: project) { place = .thread($0) }.id(project)
                    case nil: Color.ground
                    }
                }
                .toolbar { heading }
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            }
            .inspector(isPresented: Binding { details && current != nil } set: { details = $0 }) {
                if let current {
                    Details(id: current.id, close: compact ? { details = false } : nil)
                        .inspectorColumnWidth(min: 300, ideal: 380, max: 560)
                        .presentationDetents([.medium, .large])
                }
            }
        }
        #if os(macOS)
        .sheet(isPresented: $pairing) { Pairing() }
        #endif
        .onAppear {
            if compact { return }
            place = (service.nextWaiting(after: nil) ?? service.ordered.first?.id).map(Place.thread) ?? .new(service.projects.first ?? "")
            details = !Metric.touch
        }
        .onChange(of: place) { if compact { details = false } }
    }

    @ViewBuilder private var more: some View {
        #if os(macOS)
        if hosting { Button("Settings…", systemImage: "gearshape") { openSettings() } } else { signOutButton }
        #else
        signOutButton
        #endif
    }
    private var signOutButton: some View { Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", action: signOut) }
    #if os(macOS)
    private var hosting: Bool { (service as? Remote)?.isLocal == true }
    #endif

    @ToolbarContentBuilder private var heading: some ToolbarContent {
        ToolbarItem(placement: compact ? .principal : .navigation) {
            Text(place == nil ? "" : current?.title ?? "New thread").font(.face(.serif, 17)).lineLimit(1).padding(.horizontal, Metric.touch ? 0 : 8).fixedSize(horizontal: !compact, vertical: false)
        }
        .sharedBackgroundVisibility(.hidden)
        if let current {
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .primaryAction) {
                Button { details.toggle() } label: {
                    if compact || current.edits.isEmpty { Label("Changes", systemImage: "plus.forwardslash.minus") } else { Text(changedLines(current.edits)).font(.face(.sansMedium, 13)).accessibilityLabel("Changes") }
                }
                .tint(.ink)
            }
        }
    }
}

struct ThreadList: View {
    @Binding var place: Place?
    let compact: Bool // passed in, because an iPad sidebar reports itself as compact
    @Environment(Service.self) private var service
    @State private var folded: Set<String> = []
    @State private var waiting = false

    var body: some View {
        List(selection: $place) {
            if !service.waiting.isEmpty {
                Section(isExpanded: $waiting) {
                    // Buttons, because the same threads are selectable rows in their projects
                    ForEach(service.waiting) { thread in Button { place = .thread(thread.id) } label: { row(thread) }.buttonStyle(.plain) }.listRowBackground(plate)
                } header: {
                    HStack(spacing: 6) {
                        Text("Needs you").foregroundStyle(Color.ink)
                        Text("\(service.waiting.count)").foregroundStyle(Color.copper)
                    }
                    .font(.face(.sansBold, Metric.touch ? 16 : 13)).accessibilityElement(children: .combine)
                }
            }
            ForEach(service.projects, id: \.self) { project in
                Section(isExpanded: Binding { !folded.contains(project) } set: { if $0 { folded.remove(project) } else { folded.insert(project) } }) {
                    ForEach(service.threads.filter { $0.project == project }) { thread in
                        row(thread).tag(Place.thread(thread.id)).accessibilityIdentifier("thread-\(thread.id)")
                    }
                    .listRowBackground(plate)
                } header: {
                    HStack {
                        Label { Text(project) } icon: { Image(systemName: "folder").foregroundStyle(Color.muted) }.font(.face(.sansMedium, Metric.touch ? 15 : 13)).foregroundStyle(Color.muted)
                        Spacer()
                        Button("New thread in \(project)", systemImage: "plus") { place = .new(project) }
                            .labelStyle(.iconOnly).font(.system(size: Metric.touch ? 13 : 11, weight: .semibold)).foregroundStyle(Color.ink)
                            .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.small)
                    }
                    .padding(.trailing, Metric.touch ? 0 : 22) // the Mac shows the chevron here on hover
                }
            }
        }
        .listStyle(.sidebar)
        .tint(.raised) // the selected row, since copper means it is your turn
        .scrollContentBackground(.hidden)
        .background(Metric.touch ? Color.ground : .clear)
        .safeAreaBar(edge: .bottom) { if service.problem != nil || service.offline { Trouble().padding(12) } }
    }

    // On a phone the rows sit on cards. Side by side, the system draws the selection.
    private var plate: Color? { compact ? .card : nil }

    private func row(_ thread: AgentThread) -> some View {
        HStack(spacing: 12) {
            Orb(status: thread.status, index: service.ordered.firstIndex { $0.id == thread.id } ?? 0)
            VStack(alignment: .leading, spacing: 1) {
                Text(thread.title).font(.face(thread.needsYou ? .sansBold : .sansMedium, Metric.touch ? 16 : 14)).foregroundStyle(Color.ink)
                Text(thread.summary).font(.face(.sans, Metric.touch ? 14 : 12)).foregroundStyle(Color.muted)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, Metric.touch ? 2 : 4).contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(thread.title). \(thread.status.name). \(thread.summary)")
        .accessibilityAddTraits(.isButton)
    }
}
