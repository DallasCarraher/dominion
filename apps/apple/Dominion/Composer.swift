import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// What the user is about to send
struct Draft {
    var text = "", files: [Attachment] = []
    var entries: [Entry] { (files.isEmpty ? [] : [Entry(.files(files.map(\.name)))]) + (text.isEmpty ? [] : [Entry(.user(text))]) }
    var title: String { AgentThread.title(text.isEmpty ? files.first?.name ?? "New thread" : text) }
}

struct Composer: View {
    enum Mode { case new, busy, idle }
    @Binding var draft: Draft // kept by the screen, so a half-written message survives while the composer is out of sight
    let mode: Mode
    var blocked = false // no model account can pay for it yet
    let send: (Draft) -> Void, stop: () -> Void
    @State private var trouble: String?
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    #if os(iOS)
    @AppStorage("alwaysShowComposer") private var alwaysShown = true
    @State private var dictation = Dictation()
    @State private var filming = false
    #endif
    @FocusState private var focused: Bool

    private var typed: String { draft.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var empty: Bool { typed.isEmpty && draft.files.isEmpty }
    private var stops: Bool { mode == .busy && empty }
    #if os(iOS)
    private var listens: Bool { mode != .busy && empty || dictation.listening }
    #else
    private let listens = false // a Mac has its own dictation key
    #endif
    private static let side: CGFloat = Metric.touch ? 48 : 38

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let trouble { Text(trouble).font(.face(.sans, 14)).foregroundStyle(Color.rose).padding(.horizontal, 8) }
            GlassEffectContainer(spacing: 0) {
                HStack(alignment: .bottom, spacing: 8) { plus; field; go }
            }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, maxSelectionCount: 5, matching: .any(of: [.images, .videos]))
        .onChange(of: photos) {
            let chosen = photos
            photos = []
            for item in chosen {
                Task {
                    guard let type = item.supportedContentTypes.first, let data = try? await item.loadTransferable(type: Data.self) else { trouble = "That could not be opened."; return }
                    add(data, name: type.conforms(to: .image) ? "photo" : "video", type: type)
                }
            }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            for url in (try? result.get()) ?? [] {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                // The size is checked first, so a huge file is never read
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.limit else { trouble = "\(url.lastPathComponent) is over 20 MB."; continue }
                guard let data = try? Data(contentsOf: url) else { trouble = "\(url.lastPathComponent) could not be opened."; continue }
                add(data, name: url.deletingPathExtension().lastPathComponent, type: UTType(filenameExtension: url.pathExtension) ?? .data, ending: url.pathExtension)
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $filming) { Camera { data, type in add(data, name: type == .movie ? "video" : "photo", type: type) }.ignoresSafeArea() }
        .onChange(of: dictation.text) { draft.text = dictation.text }
        .onChange(of: dictation.trouble) { trouble = dictation.trouble }
        .onDisappear { dictation.stop() }
        #else
        .onAppear { if mode == .new { focused = true } } // a phone would cover the wizard with its keyboard
        #endif
    }

    private var plus: some View {
        Menu {
            #if os(iOS)
            if UIImagePickerController.isSourceTypeAvailable(.camera) { Button("Take Photo or Video", systemImage: "camera") { filming = true } }
            #endif
            Button("Photo Library", systemImage: "photo.on.rectangle") { pickingPhotos = true }
            Button("Choose Files", systemImage: "folder") { pickingFiles = true }
            #if os(iOS)
            Divider()
            Toggle("Always Show Composer", systemImage: "keyboard", isOn: $alwaysShown)
            #endif
        } label: { symbol("plus") }
            .menuOrder(.fixed).menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).glassEffect(.regular.interactive(), in: .circle).accessibilityLabel("Attach")
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !draft.files.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(draft.files.enumerated()), id: \.offset) { i, file in
                            FileChip(name: file.name, data: file.data).overlay(alignment: .topTrailing) {
                                Button("Remove \(file.name)", systemImage: "xmark.circle.fill") { draft.files.remove(at: i) }
                                    .labelStyle(.iconOnly).font(.system(size: 18)).buttonStyle(.plain).foregroundStyle(Color.ground, Color.ink)
                                    .frame(width: Metric.touch ? 44 : 24, height: Metric.touch ? 44 : 24, alignment: .topTrailing).contentShape(.rect).offset(x: 5, y: -5)
                            }
                        }
                    }
                    .padding(.top, 12).padding(.horizontal, 14)
                }
                .scrollIndicators(.hidden)
            }
            HStack(alignment: .bottom, spacing: 0) {
                TextField("Message", text: $draft.text, prompt: Text(mode == .new ? "Describe a task" : mode == .busy ? "Add something" : "Message").foregroundStyle(Color.muted), axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...7).focused($focused).tint(.copper).padding(.leading, 18).padding(.vertical, Metric.touch ? 13 : 9).padding(.trailing, 12)
                    .onKeyPress(keys: [.return], phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        if !empty { submit() }
                        return .handled
                    }
                    .accessibilityIdentifier("message")
                #if os(iOS)
                if !listens { Button { dictation.start(after: draft.text) } label: { symbol("mic").foregroundStyle(Color.muted) }.buttonStyle(.plain).accessibilityLabel("Dictate") }
                #endif
            }
        }
        .contentShape(.rect).onTapGesture { focused = true }
        .glassEffect(.regular, in: .rect(cornerRadius: Self.side / 2)) // interactive glass takes the taps meant for a menu that lies over it
    }

    // The one round button: listen, send or stop
    @ViewBuilder private var go: some View {
        #if os(iOS)
        if listens {
            Button { if dictation.listening { dictation.stop() } else { dictation.start(after: draft.text) } } label: { symbol(dictation.listening ? "waveform" : "mic").foregroundStyle(dictation.listening ? Color.ground : .ink) }
                .buttonStyle(.plain).glassEffect(dictation.listening ? .regular.tint(.copper).interactive() : .regular.interactive(), in: .circle)
                .accessibilityLabel(dictation.listening ? "Stop dictating" : "Dictate")
        } else { submitButton }
        #else
        submitButton
        #endif
    }
    private var submitButton: some View {
        let ready = stops || !empty && !blocked
        return Button(action: submit) { symbol(stops ? "stop.fill" : "arrow.up").foregroundStyle(ready ? Color.ground : .muted) }
            .buttonStyle(.plain).background(stops ? Color.ink : ready ? .copper : .raised, in: .circle).disabled(!ready)
            .accessibilityLabel(stops ? "Stop" : mode == .new ? "Start" : "Send")
    }
    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: Metric.touch ? 18 : 14, weight: .medium)).frame(width: Self.side, height: Self.side).contentShape(.circle)
    }

    private func submit() {
        if stops { return stop() }
        if empty || blocked { return }
        let ready = Draft(text: typed, files: draft.files)
        #if os(iOS)
        dictation.stop()
        #endif
        draft = Draft(); trouble = nil; focused = false
        send(ready)
    }

    // MARK: Attached files

    private static let limit = 20 << 20
    private func add(_ data: Data, name: String, type: UTType, ending: String? = nil) {
        trouble = nil
        var file = Attachment(name: "\(name).\(ending ?? type.preferredFilenameExtension ?? "bin")", data: data)
        // Models read pictures up to about this size, and none of them reads HEIC
        if type.conforms(to: .image), !type.conforms(to: .gif), !type.conforms(to: .svg), let small = Picture.jpeg(data) { file = Attachment(name: name + ".jpg", data: small) }
        if file.data.count > Self.limit { trouble = "\(file.name) is over 20 MB."; return }
        if draft.files.reduce(file.data.count, { $0 + $1.data.count }) > 2 * Self.limit { trouble = "That is more than 40 MB together."; return }
        draft.files.append(file)
    }
}

nonisolated enum Picture {
    static func small(_ data: Data, _ side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
    }
    static func jpeg(_ data: Data) -> Data? {
        guard let image = small(data, 2000) else { return nil }
        let out = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(file) ? out as Data : nil
    }
}

// A picture shows itself, and any other file its name
struct FileChip: View {
    let name: String, data: Data?
    var body: some View {
        if let data, let image = Picture.small(data, 240) {
            Image(decorative: image, scale: 1).resizable().scaledToFill().frame(width: 60, height: 60).clipShape(.rect(cornerRadius: Metric.block)).accessibilityLabel(name)
        } else {
            Label(name, systemImage: "doc").font(.face(.sans, 14)).lineLimit(1).frame(maxWidth: 200).padding(.horizontal, 14).frame(height: 44).background(Color.raised, in: .rect(cornerRadius: Metric.block))
        }
    }
}

// MARK: The row above the message box

// One glass pill with a main part and a menu
struct SplitPill<Label: View, Options: View>: View {
    let name: String, off: Bool, action: () -> Void
    @ViewBuilder let label: Label
    @ViewBuilder let options: Options
    private static var height: CGFloat { Metric.touch ? 44 : 32 }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) { label.padding(.leading, 12).padding(.trailing, 10).frame(height: Self.height).contentShape(.rect) }.disabled(off).accessibilityLabel(name)
            Color.rule.frame(width: 1, height: 20)
            Menu { options } label: { Image(systemName: "chevron.down").font(.system(size: 12, weight: .medium)).frame(width: 38, height: Self.height).contentShape(.rect) }
                .menuOrder(.fixed).menuStyle(.button).menuIndicator(.hidden).accessibilityLabel("More for \(name)")
        }
        .buttonStyle(.plain).font(.face(.sansMedium, 15)).glassEffect(.regular.interactive(), in: .capsule)
    }
}

struct ThreadPills: View {
    let thread: AgentThread, show: () -> Void
    @Environment(Service.self) private var service
    @AppStorage private var seen: String

    init(thread: AgentThread, show: @escaping () -> Void) {
        self.thread = thread; self.show = show
        _seen = AppStorage(wrappedValue: "", "seen-\(thread.id)")
    }

    private var sum: String { "\(thread.edits.count) \(changedLines(thread.edits))" }
    var body: some View {
        let lines = countedLines(thread.edits)
        HStack(spacing: 8) {
            SplitPill(name: "Changes, \(changedLines(thread.edits))", off: false, action: open) { ring(lines.added, lines.removed) } options: {
                ForEach(Array(Set(thread.edits.map(\.file))).sorted(), id: \.self) { file in Button(file, systemImage: "doc.text", action: open) }
            }
            .overlay(alignment: .topLeading) { if seen != sum { Circle().fill(Color.copper).frame(width: 11, height: 11).offset(x: 40, y: 0).accessibilityLabel("New changes") } }
            let shipped = thread.shipped == true
            SplitPill(name: shipped ? "Shipped" : "Ship", off: shipped || thread.isBusy, action: { service.start(.ship, in: thread.id) }) {
                Label(shipped ? "Shipped" : "Ship", systemImage: shipped ? "checkmark" : "wand.and.sparkles").foregroundStyle(shipped || thread.isBusy ? Color.muted : .ink)
            } options: {
                Group {
                    Button("Ship then Archive", systemImage: "archivebox") { service.start(.ship, in: thread.id, archive: true) }
                    Button("Review", systemImage: "checklist") { service.start(.review, in: thread.id) }
                    Button("Security Review", systemImage: "checkmark.shield") { service.start(.security, in: thread.id) }
                    Button("Restack", systemImage: "square.3.layers.3d") { service.start(.restack, in: thread.id) }
                    Button("Rebase", systemImage: "arrow.triangle.pull") { service.start(.rebase, in: thread.id) }
                }
                .disabled(thread.isBusy)
            }
        }
    }
    private func open() { seen = sum; show() }

    // Green for what he added and red for what he removed, with the number of lines inside
    private func ring(_ added: Int, _ removed: Int) -> some View {
        let all = Double(max(added + removed, 1)), gap = added > 0 && removed > 0 ? 0.04 : 0, share = Double(added) / all
        return ZStack {
            Circle().trim(from: 0, to: max(share - gap, added > 0 ? 0.04 : 0)).stroke(Status.done.glass, style: .init(lineWidth: 3, lineCap: .round))
            Circle().trim(from: min(share + gap / 2, removed > 0 ? 0.92 : 1), to: 1 - gap / 2).stroke(Color.rose, style: .init(lineWidth: 3, lineCap: .round))
            Text((added + removed).formatted(.number.notation(.compactName))).font(.face(.sansMedium, Metric.touch ? 11 : 9)).minimumScaleFactor(0.6).lineLimit(1).padding(4)
        }
        .frame(width: Metric.touch ? 30 : 24, height: Metric.touch ? 30 : 24)
    }
}

#if os(iOS)
// Apple's camera
struct Camera: UIViewControllerRepresentable {
    let taken: (Data, UTType) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeMedium
        picker.videoMaximumDuration = 60
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(taken: taken, close: { dismiss() }) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let taken: (Data, UTType) -> Void, close: () -> Void
        init(taken: @escaping (Data, UTType) -> Void, close: @escaping () -> Void) { self.taken = taken; self.close = close }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let video = info[.mediaURL] as? URL, let data = try? Data(contentsOf: video) { taken(data, UTType(filenameExtension: video.pathExtension) ?? .movie) }
            else if let data = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9) { taken(data, .jpeg) }
            close()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { close() }
    }
}
#endif
