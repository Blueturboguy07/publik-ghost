import AVFoundation
import Speech
import Observation

@MainActor @Observable
final class PlaceDictation {
    private(set) var text = ""
    private(set) var listening = false
    private(set) var error: String?
    private let engine = AVAudioEngine()
    private var task: SFSpeechRecognitionTask?
    private var token = UUID()
    private var installed = false
    private var sessionActive = false

    func start() {
        stop()
        error = nil
        text = ""
        listening = true
        let id = token
        Task { [self] in
            guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
                error = "On-device dictation is unavailable for this language."
                stop()
                return
            }
            let permission = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard id == token else { return }
            guard permission == .authorized else {
                error = "Allow speech recognition in Settings to dictate a place."
                stop()
                return
            }
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard id == token else { return }
            guard allowed else {
                error = "Allow microphone access in Settings to dictate a place."
                stop()
                return
            }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record, mode: .measurement)
                try session.setActive(true)
                sessionActive = true
                let input = engine.inputNode
                let format = input.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.featureUnsupported) }
                let request = SFSpeechAudioBufferRecognitionRequest()
                request.requiresOnDeviceRecognition = true
                request.shouldReportPartialResults = true
                Self.install(input, format: format, request: request)
                installed = true
                try engine.start()
                task = recognizer.recognitionTask(with: request) { [weak self] result, failure in
                    let words = result?.bestTranscription.formattedString
                    let done = result?.isFinal == true || failure != nil
                    let isOff = (failure as NSError?).map { $0.domain == "kLSRErrorDomain" && $0.code == 201 } ?? false
                    let failed = failure != nil
                    Task { @MainActor in
                        guard let self, self.token == id else { return }
                        if let words { self.text = words }
                        if failed, self.text.isEmpty {
                            self.error = isOff ? "Turn on Dictation in Settings › General › Keyboard."
                                : "Dictation heard no place. Try again, or type it."
                        }
                        if done { self.stop() }
                    }
                }
                try await Task.sleep(for: .seconds(15))
                if token == id { stop() }
            } catch {
                self.error = "Dictation is unavailable. Try typing a place."
                stop()
            }
        }
    }

    nonisolated private static func install(_ input: AVAudioInputNode, format: AVAudioFormat,
                                            request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    /// The search closed: the reason of a failed try goes away too.
    func close() {
        stop()
        error = nil
    }

    func stop() {
        token = UUID()
        listening = false
        if installed {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            installed = false
        }
        task?.cancel()
        task = nil
        if sessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            sessionActive = false
        }
    }
}
