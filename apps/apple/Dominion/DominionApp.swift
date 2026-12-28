import SwiftUI

@main struct DominionApp: App {
    init() { Typeface.register() }

    var body: some Scene {
        #if os(macOS)
        Window("Dominion", id: "main") {
            root.frame(minWidth: 900, minHeight: 600).toolbar(removing: .title).toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
            .defaultSize(width: 1360, height: 860)
            .commands { SidebarCommands(); InspectorCommands() }
        #else
        WindowGroup { root }
        #endif
    }
    private var root: some View {
        Root().font(.face(.sans, 15)).foregroundStyle(Color.ink).preferredColorScheme(.dark)
    }
}

// The client opens as a circle out of the lantern
struct Root: View {
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var service: Service?
    @State private var opened: CGFloat = 0
    @State private var arrived = false

    var body: some View {
        ZStack {
            if let service {
                Client { service.close(); Saved.clear(); self.service = nil; arrived = false; opened = 0 }.environment(service)
            }
            if !arrived {
                GeometryReader { space in
                    let scene = NightScene(size: space.size)
                    Login(scene: scene, enter: enter).clipShape(Opening(center: scene.lantern, progress: opened), style: FillStyle(eoFill: true))
                }
                .ignoresSafeArea(.container)
                .allowsHitTesting(service == nil)
            }
        }
        .background(Color.ground, ignoresSafeAreaEdges: .all)
    }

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
    let scene: NightScene, enter: (Service) -> Void
    @State private var address = "127.0.0.1:4242"
    @State private var code = ""
    @State private var trouble: String?
    @State private var connecting = false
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
            if let saved = Saved.read() { (address, code) = saved; connect(); return }
            #if os(macOS)
            code = Saved.local
            #else
            address = ""
            #endif
        }
    }

    @ViewBuilder private var title: some View {
        Image("Logo").resizable().scaledToFit().frame(maxHeight: 96).accessibilityLabel("Dominion")
        Text("A wizard is never late.").font(.face(.serif, 28)).tracking(-0.5).shadow(color: .ground, radius: 7)
    }
    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) { input("Your Mac’s address", $address, 0); input("Code", $code, 1) }
            }
            if let trouble { Label(trouble, systemImage: "exclamationmark.circle").font(.face(.sans, 14)).padding(.horizontal, 18).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).glassEffect(.regular.tint(.rose.opacity(0.35)), in: .rect(cornerRadius: Metric.card)) }
            Button(action: connect) { Text(connecting ? "Connecting…" : "Connect").frame(maxWidth: .infinity).foregroundStyle(Color.ground) }.glass(primary: true).disabled(connecting)
            Button { enter(Demo()) } label: { Text("Look around the demo").frame(maxWidth: .infinity) }.glass()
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
        guard let url = Remote.url(address), !code.isEmpty else { trouble = "Enter the address and code your agent printed."; return }
        let remote = Remote(address: url, code: code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        connecting = true; trouble = nil; field = nil
        Task {
            defer { connecting = false }
            do { try await remote.connect(); Saved.write(address, code); enter(remote) }
            catch { trouble = (error as? Remote.Refused)?.errorDescription ?? "No answer from \(address). Check that the agent is running." }
        }
    }
}
