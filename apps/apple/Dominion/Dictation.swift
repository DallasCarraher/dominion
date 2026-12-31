#if os(iOS)
import AVFoundation
import Speech

// Turns speech into text while the microphone button is on
@Observable final class Dictation {
    private(set) var listening = false
    private(set) var text = ""
    private(set) var trouble: String?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var turn = 0 // tells a late result from the current one

    func start(after typed: String) {
        guard !listening else { return }
        trouble = nil; listening = true; turn += 1
        let turn = turn, before = typed.isEmpty || typed.last?.isWhitespace == true ? typed : typed + " "
        Task {
            guard await Self.allowed() else { return fail("Allow the microphone and speech recognition for Dominion in the Settings app.") }
            guard listening, turn == self.turn else { return }
            guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { return fail("Dictation is not available right now.") }
            let engine = AVAudioEngine(), request = SFSpeechAudioBufferRecognitionRequest()
            request.addsPunctuation = true
            do {
                try AVAudioSession.sharedInstance().setCategory(.record, mode: .measurement, options: .duckOthers)
                try AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
                guard engine.inputNode.outputFormat(forBus: 0).sampleRate > 0 else { return fail("There is no microphone.") }
                Self.listen(engine, request)
                try engine.start()
            } catch { return fail("The microphone could not start.") }
            self.engine = engine; self.request = request
            task = Self.recognize(recognizer, request) { [weak self] heard, ended in
                Task { @MainActor in
                    guard let self, turn == self.turn else { return }
                    if let heard, self.listening { self.text = before + heard }
                    if ended { self.stop() }
                }
            }
        }
    }
    func stop() {
        guard listening else { return }
        listening = false; turn += 1
        engine?.stop(); engine?.inputNode.removeTap(onBus: 0); request?.endAudio(); task?.cancel()
        engine = nil; request = nil; task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    private func fail(_ text: String) { trouble = text; stop() }

    private nonisolated static func allowed() async -> Bool {
        let speech = await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) } }
        return speech ? await AVAudioApplication.requestRecordPermission() : false
    }
    // These closures run on the system's own threads, so they must not belong to the main actor
    private nonisolated static func listen(_ engine: AVAudioEngine, _ request: SFSpeechAudioBufferRecognitionRequest) {
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: engine.inputNode.outputFormat(forBus: 0)) { buffer, _ in request.append(buffer) }
    }
    private nonisolated static func recognize(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechRecognitionRequest, heard: @escaping @Sendable (String?, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in heard(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true) }
    }
}
#endif
