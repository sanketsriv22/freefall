#if os(macOS)
import AVFoundation
import Foundation
import Speech

/// Push-to-talk dictation: tap the mic, speak, tap again (or pause) to send.
@MainActor
final class SpeechInput: ObservableObject {
    @Published private(set) var isListening = false

    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var transcript = ""

    func toggle() {
        if isListening {
            finish(submit: true)
        } else {
            Task { await start() }
        }
    }

    private func start() async {
        guard await Self.microphoneAllowed() else {
            onError?("Microphone access is off. Allow Freefall in System Settings › Privacy & Security › Microphone.")
            return
        }
        guard await Self.speechRecognitionAllowed() else {
            onError?("Speech Recognition access is off. Allow Freefall in System Settings › Privacy & Security › Speech Recognition.")
            return
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            onError?("Speech recognition is not available right now.")
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0),
                         block: Self.tap(appendingTo: request))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            onError?("Could not start the microphone: \(error.localizedDescription)")
            return
        }

        transcript = ""
        self.request = request
        recognition = recognizer.recognitionTask(with: request, resultHandler: Self.resultHandler(for: self))
        isListening = true
    }

    func finish(submit: Bool) {
        guard isListening else { return }
        isListening = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        recognition?.cancel()
        request = nil
        recognition = nil
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if submit && !text.isEmpty { onFinal?(text) }
    }

    private func received(text: String?, ended: Bool) {
        guard isListening else { return }
        if let text {
            transcript = text
            onPartial?(text)
        }
        if ended { finish(submit: true) }
    }

    // Built outside the main actor: these run on audio and recognition threads.
    nonisolated private static func tap(appendingTo request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    nonisolated private static func resultHandler(for owner: SpeechInput)
        -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void
    {
        { [weak owner] result, error in
            let text = result?.bestTranscription.formattedString
            let ended = error != nil || (result?.isFinal ?? false)
            Task { @MainActor in owner?.received(text: text, ended: ended) }
        }
    }

    private static func microphoneAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    private static func speechRecognitionAllowed() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }
}
#endif
