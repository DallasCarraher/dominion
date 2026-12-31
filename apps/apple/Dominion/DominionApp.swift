import SwiftUI

@main struct DominionApp: App {
    init() { Typeface.register() }
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var delegate: Delegate
    #endif

    var body: some Scene {
        #if os(macOS)
        Window("Dominion", id: "main") {
            root.frame(minWidth: 900, minHeight: 600).toolbar(removing: .title).toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
            .defaultSize(width: min(1360, NSScreen.main?.visibleFrame.width ?? 1360), height: 860)
            .commands { SidebarCommands(); InspectorCommands() }
        Settings { styled(Preparation()) }
        #else
        WindowGroup { root }
        #endif
    }
    private var root: some View { styled(Root()) }
    private func styled(_ view: some View) -> some View {
        view.font(.face(.sans, 15)).foregroundStyle(Color.ink).preferredColorScheme(.dark)
    }
}

// The client opens as a circle out of the lantern
struct Root: View {
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var service: Service?
    @State private var opened: CGFloat = 0
    @State private var arrived = false
    @State private var link: URL?

    var body: some View {
        ZStack {
            if let service {
                Client(signOut: leave).environment(service)
            }
            if !arrived {
                GeometryReader { space in
                    let scene = NightScene(size: space.size)
                    Login(scene: scene, link: link, enter: enter).clipShape(Opening(center: scene.lantern, progress: opened), style: FillStyle(eoFill: true))
                }
                .ignoresSafeArea(.container)
                .allowsHitTesting(service == nil)
            }
        }
        .background(Color.ground, ignoresSafeAreaEdges: .all)
        #if os(iOS)
        .onOpenURL { if service != nil { leave() }; link = $0 } // the code a Mac shows
        #endif
    }

    private func leave() { service?.close(); Saved.clear(.mac); Saved.clear(.fly); service = nil; arrived = false; opened = 0; link = nil }
    private func enter(_ service: Service) {
        self.service = service
        if calm { opened = 1; arrived = true; return }
        withAnimation(.scene) { opened = 1 } completion: { arrived = true }
    }
}

// Everything but a growing circle, so the login picture opens and the client behind it stays unclipped
nonisolated struct Opening: Shape {
    let center: CGPoint
    var progress: CGFloat
    var animatableData: CGFloat { get { progress } set { progress = newValue } }
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if progress <= 0 { return path }
        let far = hypot(max(center.x, rect.width - center.x), max(center.y, rect.height - center.y)), r = 18 + (far - 18) * progress
        path.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        return path
    }
}

// Where the 1536 by 1024 picture and its lantern land. An upright screen keeps the wizard in view instead of the middle.
struct NightScene {
    let size: CGSize
    var narrow: Bool { size.width < size.height }
    var scale: CGFloat { max(size.width / 1536, size.height / 1024) }
    var origin: CGPoint { CGPoint(x: (size.width - 1536 * scale) * (narrow ? 0.2 : 0.5), y: (size.height - 1024 * scale) * 0.6) }
    var lantern: CGPoint { CGPoint(x: origin.x + 481 * scale, y: origin.y + 497 * scale) }
}

struct Login: View {
    let scene: NightScene, link: URL?, enter: (Service) -> Void
    @State private var address = ""
    @State private var code = ""
    @State private var trouble: String?
    @State private var connecting = false
    @State private var attempt: Task<Void, Never>?
    @State private var typing = Metric.touch // a Mac runs its own agent unless you type another address
    @State private var flying = false
    @State private var fly: Remote? // set up just now, with GitHub and projects still to come
    #if os(macOS)
    @State private var preparing = false
    #endif
    @FocusState private var field: Int?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if scene.narrow {
                VStack(alignment: .leading, spacing: 14) { title; Spacer(); form }.frame(maxWidth: 432)
                    .padding(.horizontal, 20).padding(.top, 84).padding(.bottom, 32)
            } else {
                VStack(alignment: .leading, spacing: 26) { title; form.frame(maxWidth: 304) }
                    .frame(maxWidth: 432, alignment: .leading)
                    .offset(x: scene.size.width * 0.37, y: scene.size.height * 0.11)
            }
        }
        .frame(width: scene.size.width, height: scene.size.height, alignment: .topLeading)
        .background(alignment: .topLeading) {
            Art.image("night").resizable()
                .frame(width: 1536 * scene.scale, height: 1024 * scene.scale)
                .offset(x: scene.origin.x, y: scene.origin.y)
                .accessibilityHidden(true)
        }
        .clipped()
        .onAppear {
            if link != nil { return }
            let fly = Saved.read(.fly), mac = Saved.read(.mac)
            #if os(macOS)
            if mac == nil, Host.shared.ready { return host(with: fly) }
            #endif
            if let mac { (address, code) = (mac.address.absoluteString, mac.code); typing = true }
            let saved = [mac, fly].compactMap(\.self)
            if !saved.isEmpty { resume(saved) }
        }
        // Fills in the form and waits for you, because any web page can open a link
        .onChange(of: link, initial: true) {
            guard let link, let parts = URLComponents(url: link, resolvingAgainstBaseURL: false), let host = parts.host, let given = parts.queryItems?.first(where: { $0.name == "code" })?.value else { return }
            attempt?.cancel()
            address = "\(host):\(parts.port ?? 4242)"; code = given; trouble = nil; connecting = false
        }
        .sheet(isPresented: $flying, onDismiss: {
            guard let fly else { return }
            let mac = Saved.read(.mac)
            mac?.follow()
            enter(Fleet([mac, fly].compactMap(\.self)))
        }) { FlySheet(remote: fly, connected: { Saved.write($0); fly = $0 }, disconnect: nil) }
        #if os(macOS)
        .sheet(isPresented: $preparing) { Preparation { host() } }
        #endif
    }

    @ViewBuilder private var title: some View {
        Image("Logo").resizable().scaledToFit().frame(maxHeight: 96).accessibilityLabel("Dominion")
        Text("A wizard is never late.").font(.face(.serif, 28)).tracking(-0.5).shadow(color: .ground, radius: 7)
    }
    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            if typing {
                GlassEffectContainer(spacing: 10) {
                    VStack(spacing: 10) { input("Your Mac’s address", $address, 0); input("Code", $code, 1) }
                }
            }
            if let trouble { Label(trouble, systemImage: "exclamationmark.circle").font(.face(.sans, 14)).padding(.horizontal, 18).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).glassEffect(.regular.tint(.rose.opacity(0.35)), in: .rect(cornerRadius: Metric.card)) }
            Button(action: begin) { Text(connecting ? "Connecting…" : typing ? "Connect" : "Start on this Mac").frame(maxWidth: .infinity).foregroundStyle(Color.ground) }.glass(primary: true).disabled(connecting)
            Button { flying = true } label: { Text("Use Fly.io instead").frame(maxWidth: .infinity) }.glass().disabled(connecting)
            Button { enter(Demo()) } label: { Text("Look around the demo").frame(maxWidth: .infinity) }.glass()
            #if os(macOS)
            Button(typing ? "Use this Mac" : "Use an agent on another Mac") { typing.toggle(); trouble = nil }.buttonStyle(.plain).font(.face(.sans, 14)).shadow(color: .ground, radius: 5).frame(maxWidth: .infinity).disabled(connecting)
            #endif
        }
        .font(.face(.sansMedium, 16)).controlSize(Metric.touch ? .large : .extraLarge).buttonBorderShape(.capsule)
    }
    private func input(_ name: String, _ text: Binding<String>, _ index: Int) -> some View {
        TextField(name, text: text, prompt: Text(name).foregroundStyle(Color.muted))
            .font(.face(.sans, 16)).textFieldStyle(.plain).focused($field, equals: index).autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never).keyboardType(.URL)
            #endif
            .padding(.horizontal, 20).frame(height: Metric.touch ? 50 : 40).contentShape(.capsule).glassInput()
            .onTapGesture { field = index }
            .onSubmit { if index == 0 { field = 1 } else { connect() } }
    }

    private func connect() {
        open {
            let remote = try await Remote.mac(address, code)
            if !Task.isCancelled { Saved.write(remote) }
            let fly = Saved.read(.fly)
            fly?.follow()
            return Fleet([remote, fly].compactMap(\.self))
        }
    }
    // Opens as soon as one machine answers. The others join when they do.
    private func resume(_ saved: [Remote]) {
        open {
            let answered = await withTaskGroup(of: Remote?.self) { group in
                for remote in saved { group.addTask { (try? await remote.connect()) == nil ? nil : remote } }
                for await one in group { if let one { return one as Remote? } }
                return nil
            }
            guard answered != nil else { throw Remote.Refused(errorDescription: saved.count > 1 ? "Neither your Mac nor Fly.io answers." : saved[0].kind == .fly ? "Fly.io does not answer. Are you online?" : "Your Mac does not answer. Check that Dominion is open there, and that Tailscale is on.") }
            for remote in saved where remote.offline || remote.host.isEmpty { remote.follow() }
            return Fleet(saved)
        }
    }
    private func open(_ work: @escaping () async throws -> Service) {
        connecting = true; trouble = nil; field = nil
        attempt = Task {
            let result: Result<Service, any Error>
            do { result = .success(try await work()) } catch { result = .failure(error) }
            if Task.isCancelled { return } // a scanned code took over
            connecting = false
            switch result {
            case .success(let service): enter(service)
            case .failure(let error): trouble = error.localizedDescription
            }
        }
    }
    private func begin() {
        #if os(macOS)
        if !typing { if Host.shared.ready { host() } else { preparing = true }; return }
        #endif
        connect()
    }
    #if os(macOS)
    private func host(with fly: Remote? = Saved.read(.fly)) {
        open {
            let remote = try await Host.shared.start()
            fly?.follow()
            return Fleet([remote, fly].compactMap(\.self))
        }
    }
    #endif
}
