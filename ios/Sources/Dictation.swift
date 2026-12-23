import AVFoundation
import Observation
import Speech

/// Speech to text while the microphone button is held.
@MainActor @Observable
final class Dictation {
    private(set) var isOn = false
    /// Listens until the person stops talking, not while a button is held.
    private(set) var isHandsFree = false
    private(set) var text = ""
    var problem: String?
    /// The problem can only be solved in the Settings app.
    private(set) var needsSettings = false

    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var recorder: SpeechRecorder?
    /// Increases with each recording: late results of an old one are dropped.
    @ObservationIgnored private var round = 0

    func start() async {
        round += 1
        let mine = round
        text = ""
        needsSettings = false
        isHandsFree = false
        isStarting = true
        defer { if mine == round { isStarting = false } }
        // The system's questions end the touch, so this hold only asks.
        let asks = AVAudioApplication.shared.recordPermission == .undetermined
            || SFSpeechRecognizer.authorizationStatus() == .notDetermined
        guard await AVAudioApplication.requestRecordPermission() else {
            return fail("Skyfall may not use the microphone. Turn on Microphone for it in the Settings app.", settings: true)
        }
        guard await Self.speechStatus() == .authorized else {
            return fail("Skyfall may not use speech recognition. Turn it on for Skyfall in the Settings app.", settings: true)
        }
        if asks { return fail("The microphone is ready. Tap it and speak, or hold it.") }
        // Released already.
        guard mine == round else { return }
        do {
            recorder = try SpeechRecorder { [weak self] heard in
                Task { @MainActor in
                    guard let self, self.round == mine else { return }
                    self.text = heard
                }
            }
            isOn = true
        } catch {
            fail("Dictation did not start: \(error.localizedDescription)")
        }
    }

    /// Go on without a finger on the button; `said` gets the words after a pause.
    func goHandsFree(said: @escaping (String) -> Void) {
        isHandsFree = true
        let mine = round
        Task {
            var last = "", quiet = 0.0
            while mine == round, isOn || isStarting {
                try? await Task.sleep(for: .milliseconds(200))
                guard isOn, mine == round else { continue }
                quiet = text == last ? quiet + 0.2 : 0
                last = text
                if quiet > (text.isEmpty ? 7 : 1.6) { return said(await finish()) }
            }
        }
    }

    /// What was said. Waits a moment for the end of the last word.
    func finish() async -> String {
        guard isOn, let recorder else {
            round += 1
            isStarting = false
            return ""
        }
        isOn = false
        self.recorder = nil
        await recorder.finish()
        // Let the last result reach `text`.
        await Task.yield()
        round += 1
        if recorder.heard.isEmpty {
            fail(recorder.failure.map {
                "Speech recognition did not work: \($0) Check that Dictation is on in Settings \u{203A} General \u{203A} Keyboard."
            } ?? "Nothing was heard. Tap the microphone and speak, or hold it.")
        }
        return recorder.heard
    }

    func cancel() {
        round += 1
        isStarting = false
        isOn = false
        text = ""
        recorder?.stop()
        recorder = nil
    }

    private func fail(_ why: String, settings: Bool = false) {
        problem = why
        needsSettings = settings
    }

    /// Off the main actor: the answer comes on another queue.
    private nonisolated static func speechStatus() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) } }
    }
}

private enum Unavailable: LocalizedError {
    case recognizer, microphone

    var errorDescription: String? {
        switch self {
        case .recognizer: "speech recognition is not available for this language right now."
        case .microphone: "no microphone, or another app is using it."
        }
    }
}

/// The audio side, on whatever threads the system calls it on.
final class SpeechRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private let recognizer: SFSpeechRecognizer
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var heardValue = ""
    private var failureValue: String?
    private var isFinal = false

    var heard: String { lock.withLock { heardValue } }
    /// Why nothing was recognized; silence is no failure.
    var failure: String? { lock.withLock { failureValue } }

    init(onText: @escaping @Sendable (String) -> Void) throws {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { throw Unavailable.recognizer }
        self.recognizer = recognizer
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
        try audio.setActive(true, options: .notifyOthersOnDeactivation)
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.addsPunctuation = false
        request.contextualStrings = ["Safari", "Finder", "Xcode", "Notes", "Skyfall"]
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Unavailable.microphone }
        let request = request
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        engine.prepare()
        try engine.start()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            let text = lock.withLock { () -> String? in
                if let result { heardValue = result.bestTranscription.formattedString }
                if let error = error as NSError? {
                    // 1110: no speech.
                    if !isFinal, error.code != 1110 { failureValue = error.localizedDescription }
                    isFinal = true
                }
                if result?.isFinal == true { isFinal = true }
                return result == nil ? nil : heardValue
            }
            if let text { onText(text) }
        }
    }

    func finish() async {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request.endAudio()
        for _ in 0..<30 where !lock.withLock({ isFinal }) { try? await Task.sleep(for: .milliseconds(50)) }
        stop()
    }

    func stop() {
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        task?.cancel()
        task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
