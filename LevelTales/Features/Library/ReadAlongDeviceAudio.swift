import AVFoundation
import CryptoKit
import Foundation

@MainActor
final class ReadAlongDeviceAudio {
    private let speaker = AVSpeechSynthesizer()

    private static func installedVoices(locale: String) -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.caseInsensitiveCompare(locale) == .orderedSame && !$0.voiceTraits.contains(.isPersonalVoice)
        }
    }

    static func temporaryVoice(locale: String, version: UUID? = nil) -> String? {
        #if DEBUG
        if ProductScope.current.localPreview, let version, let role = PreviewVoicesStore.shared.role(for: version) {
            return PreviewVoicesStore.shared.speechID(for: role, locale: locale)
        }
        #endif
        let installed = installedVoices(locale: locale)
        if locale.hasPrefix("zh"), let enhanced = installed
            .filter({ $0.quality == .premium || $0.quality == .enhanced })
            .sorted(by: { $0.quality.rawValue > $1.quality.rawValue }).first {
            return enhanced.identifier
        }
        if let fallback = AVSpeechSynthesisVoice(language: locale), !fallback.voiceTraits.contains(.isPersonalVoice) {
            return fallback.identifier
        }
        return installed.first?.identifier
    }

    func prepare(book: UUID, revision: UUID, profile: UUID, locale: String, pages: [String],
                 voiceID: String? = nil, pageOnly: Int? = nil) async throws {
        let voice = voiceID == nil
            ? AVSpeechSynthesisVoice.speechVoices().first {
                $0.language.caseInsensitiveCompare(locale) == .orderedSame && !$0.voiceTraits.contains(.isPersonalVoice)
            }
            : Self.installedVoices(locale: locale).first { $0.identifier == voiceID }
                ?? AVSpeechSynthesisVoice(identifier: voiceID ?? "")
        guard let voice else { throw VoiceFailure("这台设备暂时没有这本绘本所选的朗读声音。") }

        let folder = Self.directory(profile: profile, key: Self.key(book, revision, voiceID))
        var root = Self.root
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
        var resource = URLResourceValues()
        resource.isExcludedFromBackup = true
        try root.setResourceValues(resource)
        for (index, text) in pages.enumerated() where pageOnly == nil || pageOnly == index {
            try Task.checkCancellation()
            if Self.track(book: book, revision: revision, profile: profile, page: index, voiceID: voiceID) != nil { continue }
            try await render(text, voice: voice, index: index, folder: folder)
        }
    }

    static func track(book: UUID, revision: UUID, profile: UUID, page: Int, voiceID: String? = nil) -> (URL, [Double])? {
        let folder = directory(profile: profile, key: key(book, revision, voiceID))
        let audio = folder.appending(path: "\(page).caf")
        let timing = folder.appending(path: "\(page).json")
        guard FileManager.default.fileExists(atPath: audio.path),
              let data = try? Data(contentsOf: timing),
              let starts = try? JSONDecoder().decode([Double].self, from: data),
              ReadAlongTimeline.sentence(at: 0, starts: starts) == 0 else { return nil }
        return (audio, starts)
    }

    static func removeDownload(profile: UUID, book: UUID, version: UUID) throws {
        let folder = root.appending(path: profile.uuidString).appending(path: book.uuidString).appending(path: version.uuidString)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    static func removeAll(profile: UUID) throws {
        let folder = root.appending(path: profile.uuidString, directoryHint: .isDirectory)
        do { try FileManager.default.removeItem(at: folder) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    private func render(_ text: String, voice: AVSpeechSynthesisVoice, index: Int, folder: URL) async throws {
        let partial = folder.appending(path: UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: partial) }
        let writer = SpeechPageWriter(url: partial)
        var starts = [Double]()
        for sentence in ReadAlongTimeline.sentences(text) {
            try Task.checkCancellation()
            let start = writer.duration
            let utterance = AVSpeechUtterance(string: sentence)
            utterance.voice = voice
            utterance.rate = voice.language.hasPrefix("zh") ? ReadAlongTemporarySpeech.rate() : AVSpeechUtteranceDefaultSpeechRate * 0.9
            let timeout = Task {
                do { try await Task.sleep(for: .seconds(25)) }
                catch { return }
                writer.abort(VoiceFailure("设备生成旁白超时。"))
                speaker.stopSpeaking(at: .immediate)
            }
            defer { timeout.cancel() }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    writer.begin(continuation)
                    speaker.write(utterance) { @Sendable buffer in writer.receive(buffer) }
                }
            } onCancel: {
                writer.abort(CancellationError())
                Task { @MainActor in self.speaker.stopSpeaking(at: .immediate) }
            }
            try Task.checkCancellation()
            guard writer.duration > start else { throw VoiceFailure("设备未能生成完整旁白。") }
            starts.append(start)
        }
        guard !starts.isEmpty else { throw VoiceFailure("绘本没有可朗读的句子。") }
        writer.close()
        let files = FileManager.default
        try files.setAttributes(protection, ofItemAtPath: partial.path)
        let audio = folder.appending(path: "\(index).caf")
        if files.fileExists(atPath: audio.path) { try files.removeItem(at: audio) }
        try files.moveItem(at: partial, to: audio)
        try JSONEncoder().encode(starts).write(to: folder.appending(path: "\(index).json"),
                                               options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private var protection: [FileAttributeKey: Any] {
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    }

    private static var root: URL {
        .applicationSupportDirectory.appending(path: "LevelTales/PrivateDeviceNarration", directoryHint: .isDirectory)
    }

    private static func key(_ book: UUID, _ revision: UUID, _ voiceID: String?) -> ReadAlongAudioKey {
        let voice = voiceID.map { identifier in
            "device-render-v2-" + SHA256.hash(data: Data(identifier.utf8)).map { String(format: "%02x", $0) }.joined()
        } ?? "device-render-v2"
        return .init(book: book, revision: revision, voice: voice)
    }

    private static func directory(profile: UUID, key: ReadAlongAudioKey) -> URL {
        root.appending(path: profile.uuidString, directoryHint: .isDirectory)
            .appending(path: key.book.uuidString, directoryHint: .isDirectory)
            .appending(path: key.revision.uuidString, directoryHint: .isDirectory)
            .appending(path: key.voice, directoryHint: .isDirectory)
    }
}

/// AVSpeechSynthesizer supplies each buffer only for the duration of its callback.
private final class SpeechPageWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL
    private var file: AVAudioFile?
    private var pending: CheckedContinuation<Void, Error>?
    private var frames: AVAudioFramePosition = 0
    private var cancelled = false

    init(url: URL) { self.url = url }

    var duration: Double {
        lock.withLock { file.map { Double(frames) / $0.processingFormat.sampleRate } ?? 0 }
    }

    func begin(_ continuation: CheckedContinuation<Void, Error>) {
        lock.withLock {
            if cancelled { continuation.resume(throwing: CancellationError()) }
            else { pending = continuation }
        }
    }

    func receive(_ buffer: AVAudioBuffer) {
        lock.withLock {
            guard let pending else { return }
            do {
                guard let pcm = buffer as? AVAudioPCMBuffer else { throw VoiceFailure("设备旁白格式不受支持。") }
                if pcm.frameLength == 0 {
                    self.pending = nil
                    pending.resume()
                    return
                }
                if file == nil {
                    file = try AVAudioFile(forWriting: url, settings: pcm.format.settings,
                                           commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                }
                try file?.write(from: pcm)
                frames += AVAudioFramePosition(pcm.frameLength)
            } catch {
                self.pending = nil
                pending.resume(throwing: error)
            }
        }
    }

    func abort(_ error: Error) {
        lock.withLock {
            cancelled = true
            pending?.resume(throwing: error)
            pending = nil
        }
    }

    func close() { lock.withLock { file = nil } }
}
