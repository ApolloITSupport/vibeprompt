import AVFoundation
import Speech

@MainActor
final class Dictation: ObservableObject {
    @Published var isRecording = false
    @Published var text = ""
    @Published var error: String?

    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "en-GB"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var committed = ""
    private var session = 0

    func toggle() {
        if isRecording { stop() } else { Task { await start() } }
    }

    func start() async {
        guard !isRecording else { return }
        error = nil
        let speech = await Self.speechPermission()
        let mic = await AVAudioApplication.requestRecordPermission()
        guard speech == .authorized, mic else {
            error = "Allow Microphone and Speech Recognition for VibePrompt in iPhone Settings."
            return
        }
        guard !isRecording else { return }
        guard let recognizer, recognizer.isAvailable else {
            error = "Speech recognition isn't available right now."
            return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audio.setActive(true, options: .notifyOthersOnDeactivation)

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.addsPunctuation = true
            req.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            request = req
            committed = text
            session += 1
            let current = session

            let input = engine.inputNode
            Self.installTap(on: input, feeding: req)
            engine.prepare()
            try engine.start()
            isRecording = true

            task = Self.recognise(with: recognizer, request: req) { [weak self] heard, utteranceEnded, finished, failure in
                Task { @MainActor in
                    guard let self, self.session == current else { return }
                    if let heard {
                        let joined = [self.committed, heard]
                            .filter { !$0.isEmpty }
                            .joined(separator: " ")
                        self.text = joined
                        // On-device recognition restarts its transcript after a pause,
                        // so bank each finished utterance.
                        if utteranceEnded { self.committed = joined }
                    }
                    if finished || failure != nil {
                        if let failure, self.isRecording { self.error = failure }
                        self.stop()
                    }
                }
            }
        } catch {
            self.error = error.localizedDescription
            stop()
        }
    }

    func stop() {
        guard request != nil else { return }
        session += 1
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // These are nonisolated because permission, audio and speech callbacks arrive off the main thread.
    private nonisolated static func speechPermission() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
    }

    private nonisolated static func installTap(on input: AVAudioInputNode, feeding req: SFSpeechAudioBufferRecognitionRequest) {
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
            req.append(buffer)
        }
    }

    private nonisolated static func recognise(
        with recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        handler: @escaping @Sendable (String?, Bool, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString,
                    result?.speechRecognitionMetadata != nil,
                    result?.isFinal ?? false,
                    error?.localizedDescription)
        }
    }
}
