import AVFAudio
import Foundation
import Observation
import Speech

@MainActor
@Observable
final class SpeechController: NSObject {
    enum CaptureState: Equatable {
        case idle
        case requestingPermission
        case listening
        case unavailable(String)
    }

    var state: CaptureState = .idle
    var transcript = ""
    var completedTranscript: String?
    var isReceivingAudio = false
    var hasDetectedVoice = false

    private let recognizer = SFSpeechRecognizer()
    private let audioEngine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var recognitionSessionID: UUID?
    private var speechActivationTask: Task<Void, Never>?
    private var silenceMonitorTask: Task<Void, Never>?
    private var endpointDetector = SpeechEndpointDetector()
    private var debugAudioBufferCount = 0

    func startListening() async {
        stopListening(deactivateSession: false)
        transcript = ""
        completedTranscript = nil
        isReceivingAudio = false
        hasDetectedVoice = false
        endpointDetector.reset()
        debugAudioBufferCount = 0
        state = .requestingPermission

        guard await speechAuthorizationGranted() else {
            state = .unavailable("Speech recognition is not available. You can type or choose a question.")
            return
        }
        guard await microphonePermissionGranted() else {
            state = .unavailable("Microphone access is off. You can type or choose a question.")
            return
        }
        guard recognizer?.isAvailable == true else {
            state = .unavailable("Speech recognition is temporarily unavailable.")
            return
        }
        guard recognizer?.supportsOnDeviceRecognition == true else {
            state = .unavailable("On-device speech recognition is not available. You can type or choose a question.")
            return
        }

        do {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.requiresOnDeviceRecognition = true
            recognitionRequest = request

            let audioSession = AVAudioSession.sharedInstance()
            try await configure(
                audioSession,
                category: .playAndRecord,
                mode: .measurement,
                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP]
            )

            if AVAudioApplication.shared.isInputMuted {
                try AVAudioApplication.shared.setInputMuted(false)
            }

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw SpeechControllerError.invalidInputFormat
            }
#if DEBUG
            let inputs = audioSession.currentRoute.inputs.map { "\($0.portName) [\($0.portType.rawValue)]" }
            print("[Speech] route inputs=\(inputs) available=\(audioSession.isInputAvailable) appMuted=\(AVAudioApplication.shared.isInputMuted)")
            print("[Speech] format=\(format) commonFormat=\(format.commonFormat.rawValue) interleaved=\(format.isInterleaved)")
#endif
            inputNode.removeTap(onBus: 0)
            if #available(iOS 27.0, *) {
                try inputNode.installAudioTap(onBus: 0, bufferSize: 1_024, format: format) { [weak self] buffer, _ in
                    let mutableBuffer = AVAudioPCMBuffer(copying: buffer)
                    request.append(mutableBuffer)
                    let level = Self.rootMeanSquareLevel(of: mutableBuffer)
                    guard let self else { return }
                    Task { @MainActor in
                        self.observeAudioLevel(level)
                    }
                }
            } else {
                inputNode.installTap(onBus: 0, bufferSize: 1_024, format: format) { [weak self] buffer, _ in
                    request.append(buffer)
                    let level = Self.rootMeanSquareLevel(of: buffer)
                    guard let self else { return }
                    Task { @MainActor in
                        self.observeAudioLevel(level)
                    }
                }
            }

            let sessionID = UUID()
            recognitionSessionID = sessionID
            recognitionTask = recognizer?.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor in
                    guard let self, self.recognitionSessionID == sessionID else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
#if DEBUG
                        print("[Speech] transcript=\(self.transcript.debugDescription) final=\(result.isFinal)")
#endif
                        if result.isFinal {
                            let completed = self.transcript
                            self.stopListening()
                            self.completedTranscript = completed
                        }
                    }
                    if let error {
#if DEBUG
                        let nsError = error as NSError
                        print("[Speech] error domain=\(nsError.domain) code=\(nsError.code) description=\(nsError.localizedDescription)")
#endif
                        self.stopListening()
                        if self.transcript.isEmpty {
                            self.state = .unavailable(self.recognitionFailureMessage(for: error))
                        }
                    }
                }
            }

            audioEngine.prepare()
            try audioEngine.start()
            state = .listening
        } catch {
            stopListening()
            state = .unavailable("I couldn’t start listening. Please type or choose a question.")
        }
    }

    func finishListening() {
        let completed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        stopListening()
        if !completed.isEmpty {
            completedTranscript = completed
        }
    }

    func stopListening(deactivateSession: Bool = true) {
        recognitionSessionID = nil
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        silenceMonitorTask?.cancel()
        silenceMonitorTask = nil
        isReceivingAudio = false
        hasDetectedVoice = false
        endpointDetector.reset()
        debugAudioBufferCount = 0
        if deactivateSession {
            deactivateAudioSession()
        }
        if case .unavailable = state { return }
        state = .idle
    }

    func speak(_ text: String) {
        stopSpeaking()
        speechActivationTask = Task { [weak self] in
            guard let self else { return }
            let audioSession = AVAudioSession.sharedInstance()
            do {
                try await configure(
                    audioSession,
                    category: .playback,
                    mode: .spokenAudio,
                    options: .duckOthers
                )
                guard !Task.isCancelled else { return }
                let utterance = AVSpeechUtterance(string: text)
                utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
                synthesizer.speak(utterance)
            } catch {
                return
            }
        }
    }

    func stopSpeaking() {
        speechActivationTask?.cancel()
        speechActivationTask = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func speechAuthorizationGranted() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    private func microphonePermissionGranted() async -> Bool {
        if AVAudioApplication.shared.recordPermission == .granted { return true }
        return await AVAudioApplication.requestRecordPermission()
    }

    private func activate(_ audioSession: AVAudioSession) async throws {
        if #available(iOS 27.0, *) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                audioSession.activate(options: []) { success, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if success {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: SpeechControllerError.activationFailed)
                    }
                }
            }
        } else {
            try audioSession.setActive(true)
        }
    }

    private func configure(
        _ audioSession: AVAudioSession,
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) async throws {
        try audioSession.setCategory(category, mode: mode, options: options)
        try await activate(audioSession)
    }

    private func deactivateAudioSession() {
        let audioSession = AVAudioSession.sharedInstance()
        if #available(iOS 27.0, *) {
            audioSession.deactivate(options: .notifyOthersOnDeactivation) { _, _ in }
        } else {
            try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func recognitionFailureMessage(for error: any Error) -> String {
#if DEBUG
        let nsError = error as NSError
        return "Speech recognition stopped (\(nsError.domain), code \(nsError.code)): \(nsError.localizedDescription)"
#else
        return "I couldn’t hear that. Please try again or type your question."
#endif
    }

    private func observeAudioLevel(_ level: Float) {
        if !isReceivingAudio {
            isReceivingAudio = true
        }

#if DEBUG
        debugAudioBufferCount += 1
        if debugAudioBufferCount.isMultiple(of: 10) {
            let decibels = level > 0 ? 20 * log10(level) : -Float.infinity
            print("[Speech] audio rms=\(level) dBFS=\(decibels) threshold=-36.48")
        }
#endif

        let detectedVoiceNow = endpointDetector.observe(level: level, at: Date())
        if detectedVoiceNow {
#if DEBUG
            print("[Speech] conversational voice level detected")
#endif
            hasDetectedVoice = true
            startSilenceMonitorIfNeeded()
        }
    }

    private func startSilenceMonitorIfNeeded() {
        guard silenceMonitorTask == nil else { return }
        silenceMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                guard self.state == .listening else { return }

                let recognizedText = self.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !recognizedText.isEmpty,
                   self.endpointDetector.hasReachedEndpoint(at: Date()) {
#if DEBUG
                    print("[Speech] sustained silence detected; submitting transcript")
#endif
                    self.finishListening()
                    return
                }
            }
        }
    }

    nonisolated private static func rootMeanSquareLevel(of buffer: AVAudioPCMBuffer) -> Float {
        guard buffer.frameLength > 0 else {
            return 0
        }

        let frameCount = Int(buffer.frameLength)
        let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
        var sumOfSquares: Double = 0

        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            guard let samples = buffer.floatChannelData?[0] else { return 0 }
            for frame in 0..<frameCount {
                let sample = Double(samples[frame * stride])
                sumOfSquares += sample * sample
            }
        case .pcmFormatInt16:
            guard let samples = buffer.int16ChannelData?[0] else { return 0 }
            for frame in 0..<frameCount {
                let sample = Double(samples[frame * stride]) / Double(Int16.max)
                sumOfSquares += sample * sample
            }
        case .pcmFormatInt32:
            guard let samples = buffer.int32ChannelData?[0] else { return 0 }
            for frame in 0..<frameCount {
                let sample = Double(samples[frame * stride]) / Double(Int32.max)
                sumOfSquares += sample * sample
            }
        default:
            return 0
        }

        return Float(sqrt(sumOfSquares / Double(frameCount)))
    }
}

struct SpeechEndpointDetector {
    static let voiceLevelThreshold: Float = 0.015
    static let requiredVoiceBuffers = 3
    static let silenceInterval: TimeInterval = 1.25

    private(set) var hasDetectedVoice = false
    private(set) var lastVoiceActivityAt: Date?
    private var consecutiveVoiceBuffers = 0

    /// Returns true only when the detector first establishes that speech has begun.
    mutating func observe(level: Float, at timestamp: Date) -> Bool {
        guard level >= Self.voiceLevelThreshold else {
            consecutiveVoiceBuffers = 0
            return false
        }

        lastVoiceActivityAt = timestamp
        consecutiveVoiceBuffers += 1
        guard !hasDetectedVoice,
              consecutiveVoiceBuffers >= Self.requiredVoiceBuffers else {
            return false
        }

        hasDetectedVoice = true
        return true
    }

    func hasReachedEndpoint(at timestamp: Date) -> Bool {
        guard hasDetectedVoice, let lastVoiceActivityAt else { return false }
        return timestamp.timeIntervalSince(lastVoiceActivityAt) >= Self.silenceInterval
    }

    mutating func reset() {
        hasDetectedVoice = false
        lastVoiceActivityAt = nil
        consecutiveVoiceBuffers = 0
    }
}

private enum SpeechControllerError: Error {
    case activationFailed
    case invalidInputFormat
}
