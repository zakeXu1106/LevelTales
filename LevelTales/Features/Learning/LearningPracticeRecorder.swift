import AVFoundation
import Observation
import Speech

@MainActor
@Observable
final class LearningPracticeRecorder {
    enum Phase {
        case ready
        case preparing
        case recording
        case analyzing
        case feedback(LearningSpeechComparison)
        case unavailable
    }

    private static let recordingSeconds = 15

    private(set) var phase: Phase = .ready
    private var sessionID: UUID?
    private var analyzer: SpeechAnalyzer?
    private var engine: AVAudioEngine?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var priorAudioSession: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    private var operation: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var results: Task<Transcript, Error>?
    private var target = ""
    private var contractions: [String: String] = [:]

    private struct Transcript {
        var text: [String] = []
        var confidenceSum = 0.0
        var confidenceCount = 0
        var confidenceMissing = false

        var averageConfidence: Double? {
            guard confidenceCount > 0, !confidenceMissing else { return nil }
            return confidenceSum / Double(confidenceCount)
        }
    }

    static func transcriber() -> SpeechTranscriber {
        SpeechTranscriber(
            locale: Locale(identifier: "en-US"),
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.transcriptionConfidence]
        )
    }

    static func isAvailable() async -> Bool {
        guard SpeechTranscriber.isAvailable else { return false }
        return await AssetInventory.status(forModules: [transcriber()]) == .installed
    }

    func start(target: String, contractions: [String: String]) {
        guard sessionID == nil else { return }
        let id = UUID()
        sessionID = id
        self.target = target
        self.contractions = contractions
        phase = .preparing
        operation = Task { [weak self] in
            await self?.begin(id: id)
        }
    }

    private func begin(id: UUID) async {
        // TODO(real-device): Verify permission, an installed en-US asset, and recognition with child voices.
        let transcriber = Self.transcriber()
        guard SpeechTranscriber.isAvailable,
              await AssetInventory.status(forModules: [transcriber]) == .installed,
              sessionID == id,
              await Self.speechPermission(),
              sessionID == id,
              await AVAudioApplication.requestRecordPermission() else {
            finishUnavailable(id: id)
            return
        }
        guard sessionID == id else { return }

        do {
            let session = AVAudioSession.sharedInstance()
            priorAudioSession = (session.category, session.mode, session.categoryOptions)
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)

            let engine = AVAudioEngine()
            let microphone = engine.inputNode
            let naturalFormat = microphone.outputFormat(forBus: 0)
            guard naturalFormat.channelCount > 0, naturalFormat.sampleRate > 0,
                  let format = await SpeechAnalyzer.bestAvailableAudioFormat(
                    compatibleWith: [transcriber], considering: naturalFormat
                  ) else {
                finishUnavailable(id: id)
                return
            }
            guard sessionID == id else { return }

            let analyzer = SpeechAnalyzer(modules: [transcriber])
            self.analyzer = analyzer
            try await analyzer.prepareToAnalyze(in: format)
            guard sessionID == id else { return }

            let stream = AsyncStream<AnalyzerInput>.makeStream()
            guard let converter = MicrophoneConverter(
                from: naturalFormat, to: format, maximumSeconds: Self.recordingSeconds
            ) else {
                finishUnavailable(id: id)
                return
            }
            continuation = stream.continuation
            results = Task {
                var transcript = Transcript()
                for try await result in transcriber.results where result.isFinal {
                    try Task.checkCancellation()
                    transcript.text.append(String(result.text.characters))
                    for run in result.text.runs {
                        let text = String(result.text[run.range].characters)
                        let count = LearningReadingText.words(in: text).count
                        guard count > 0 else { continue }
                        if let confidence = run.transcriptionConfidence, confidence.isFinite {
                            transcript.confidenceSum += confidence * Double(count)
                            transcript.confidenceCount += count
                        } else {
                            transcript.confidenceMissing = true
                        }
                    }
                }
                return transcript
            }
            try await analyzer.start(inputSequence: stream.stream)
            guard sessionID == id else { return }

            Self.installTap(on: microphone, format: naturalFormat, converter: converter, stream: stream.continuation)
            self.engine = engine
            try engine.start()
            phase = .recording
            scheduleDeadline(seconds: Self.recordingSeconds, id: id)
        } catch {
            finishUnavailable(id: id)
        }
    }

    func stop() {
        guard case .recording = phase, let id = sessionID, let analyzer, let results else { return }
        stopMicrophone()
        phase = .analyzing
        scheduleDeadline(seconds: 5, id: id)

        operation = Task { [weak self] in
            do {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                let transcript = try await results.value
                guard let self, self.sessionID == id else { return }
                let feedback = LearningSpeechComparison.compare(
                    target: self.target,
                    transcript: transcript.text.joined(separator: " "),
                    averageConfidence: transcript.averageConfidence,
                    contractions: self.contractions
                )
                self.reset()
                self.phase = .feedback(feedback)
            } catch {
                self?.finishAnalysisWithoutTranscript(id: id)
            }
        }
    }

    func reset() {
        sessionID = nil
        operation?.cancel()
        operation = nil
        deadline?.cancel()
        deadline = nil
        stopMicrophone()
        results?.cancel()
        results = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
        target = ""
        contractions = [:]
        phase = .ready
    }

    private func finishUnavailable(id: UUID) {
        guard sessionID == id else { return }
        reset()
        phase = .unavailable
    }

    private func finishAnalysisWithoutTranscript(id: UUID) {
        guard sessionID == id else { return }
        reset()
        phase = .feedback(.encouragementOnly)
    }

    private func stopMicrophone() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        continuation?.finish()
        continuation = nil
        if let (category, mode, options) = priorAudioSession {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(category, mode: mode, options: options)
            priorAudioSession = nil
        }
    }

    private func scheduleDeadline(seconds: Int, id: UUID) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds))
            } catch {
                return
            }
            guard let self, self.sessionID == id else { return }
            switch self.phase {
            case .recording:
                self.stop()
            case .analyzing:
                self.finishAnalysisWithoutTranscript(id: id)
            default:
                break
            }
        }
    }

    private static func speechPermission() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { @Sendable status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }

    private nonisolated static func installTap(
        on microphone: AVAudioInputNode,
        format: AVAudioFormat,
        converter: MicrophoneConverter,
        stream: AsyncStream<AnalyzerInput>.Continuation
    ) {
        microphone.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            guard let copy = converter.convert(buffer) else { return }
            stream.yield(AnalyzerInput(buffer: copy))
        }
    }
}

private final class MicrophoneConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private var remainingFrames: AVAudioFramePosition

    init?(from source: AVAudioFormat, to format: AVAudioFormat, maximumSeconds: Int) {
        guard let converter = AVAudioConverter(from: source, to: format) else { return nil }
        self.converter = converter
        self.format = format
        remainingFrames = AVAudioFramePosition(source.sampleRate * Double(maximumSeconds))
    }

    // Only the audio engine's serial tap callback uses the converter.
    func convert(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        // Keep capture bounded even if the main actor runs the stop timer late.
        let frames = AVAudioFramePosition(source.frameLength)
        guard frames <= remainingFrames else {
            remainingFrames = 0
            return nil
        }
        remainingFrames -= frames
        let ratio = format.sampleRate / source.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(source.frameLength) * ratio)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        let input = MicrophoneConverterInput(source)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            guard let buffer = input.take() else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0 else { return nil }
        return output
    }
}

// AVAudioConverter pulls input synchronously on the audio callback.
private final class MicrophoneConverterInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}
