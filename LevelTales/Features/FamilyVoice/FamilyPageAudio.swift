import AVFoundation
import Foundation

private struct PageManifest: Decodable {
    struct Track: Decodable { let pageNo: Int; let durationMs: Int }
    let editionId: String
    let pages: [Track]
}

/// The streaming source plays at most one authorized fragment at a time.
@MainActor
final class FamilyPageAudio: NSObject, AVAudioPlayerDelegate {
    private struct Piece {
        let id: ObjectIdentifier
        let player: AVAudioPlayer
        let continuation: CheckedContinuation<Void, Error>
    }

    private var active: Piece?
    var playbackRate: Float = 1 {
        didSet { active?.player.rate = playbackRate }
    }

    var fadeDeadline: ContinuousClock.Instant?

    func fadeOut(over seconds: Double) {
        fadeDeadline = .now.advanced(by: .seconds(seconds))
        active?.player.setVolume(0, fadeDuration: seconds)
    }
    func cancelFade() {
        fadeDeadline = nil
        active?.player.setVolume(1, fadeDuration: 0.15)
    }

    private var monitor: Task<Void, Never>?

    func play(edition: String, page: Int, from position: Double,
              prepared: (Double) -> Void, progress: @escaping (Double) -> Void) async throws {
        let client = FamilyVoiceClient.shared
        let path = "/editions/" + edition
        let manifest = try await client.decode(PageManifest.self, path + "/manifest")
        guard manifest.editionId == edition,
              manifest.pages.contains(where: { $0.pageNo == page && $0.durationMs > 0 }) else {
            throw VoiceFailure("当前页面没有可播放的音轨。")
        }
        let audioPath = path + "/pages/" + String(page) + "/audio"
        let format = try VoicePCM(prefix: try await client.segment(audioPath, from: 0, to: 4095))
        let duration = Double(format.byteCount) / Double(format.bytesPerSecond)
        let start = validPosition(position, duration: duration)
        prepared(duration)
        var offset = Int(start * Double(format.sampleRate)) * 2
        while offset < format.byteCount {
            try Task.checkCancellation()
            let count = min(format.sampleRate, format.byteCount - offset)
            let from = format.start + offset
            let pcm = try await client.segment(audioPath, from: from, to: from + count - 1)
            guard pcm.count == count else { throw VoiceFailure("音轨不完整，请重新生成。") }
            let piece = try AVAudioPlayer(data: format.wav(containing: pcm))
            let segmentStart = Double(offset) / Double(format.bytesPerSecond)
            try await playPiece(piece) { progress(segmentStart + $0) }
            offset += count
            progress(Double(offset) / Double(format.bytesPerSecond))
        }
    }

    func playLocal(url: URL, from position: Double,
                   prepared: (Double) -> Void, progress: @escaping (Double) -> Void) async throws {
        let piece = try AVAudioPlayer(contentsOf: url)
        let duration = piece.duration
        piece.currentTime = validPosition(position, duration: duration)
        prepared(duration)
        try await playPiece(piece, progress: progress)
    }

    func playClip(_ bytes: Data) async throws {
        let player = try AVAudioPlayer(data: bytes)
        try await playPiece(player) { _ in }
    }

    private func validPosition(_ position: Double, duration: Double) -> Double {
        position.isFinite && position >= 0 && position < duration ? position : 0
    }

    private func playPiece(_ player: AVAudioPlayer, progress: @escaping (Double) -> Void) async throws {
        try Task.checkCancellation()
        let id = ObjectIdentifier(player)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                stop()
                player.delegate = self
                player.enableRate = true
                player.rate = playbackRate
                active = Piece(id: id, player: player, continuation: continuation)
                guard player.play() else {
                    settle(id, result: .failure(VoiceFailure("无法开始播放。")))
                    return
                }
                if let fadeDeadline {
                    let remaining = ContinuousClock.now.duration(to: fadeDeadline).components
                    let seconds = max(0, Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
                    player.volume = SleepPlaybackState.fadeVolume(remaining: seconds)
                    player.setVolume(0, fadeDuration: seconds)
                }
                monitor = Task { [weak self, weak player] in
                    while !Task.isCancelled, self?.active?.id == id, let player {
                        progress(player.currentTime)
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.settle(id, result: .failure(CancellationError())) }
        }
        try Task.checkCancellation()
    }

    func stop() {
        guard let active else { return }
        settle(active.id, result: .failure(CancellationError()))
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            if flag { self?.settle(id, result: .success(())) }
            else { self?.settle(id, result: .failure(VoiceFailure("音轨播放中断。"))) }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            self?.settle(id, result: .failure(VoiceFailure("音轨无法读取。")))
        }
    }

    private func settle(_ id: ObjectIdentifier, result: Result<Void, Error>) {
        guard let active, active.id == id else { return }
        self.active = nil
        monitor?.cancel()
        monitor = nil
        active.player.stop()
        active.continuation.resume(with: result)
    }
}

/// Device speech resumes from its last spoken word rather than estimating a wall-clock position.
@MainActor
final class DevicePageNarrator: NSObject, AVSpeechSynthesizerDelegate {
    private struct Speech {
        let id: ObjectIdentifier
        let continuation: CheckedContinuation<Void, Error>
        let start: Int
        let onSpeechIndex: (Int) -> Void
    }

    private let speaker = AVSpeechSynthesizer()
    var playbackRate: Float = 1
    private var pending: Speech?
    var isSpeaking: Bool { pending != nil }

    override init() {
        super.init()
        speaker.delegate = self
        speaker.usesApplicationAudioSession = true
    }

    func speak(_ text: String, language: String, fromSpeechIndex offset: Int = 0, voiceID: String? = nil, volume: Float = 1, rate: Float? = nil,
               onSpeechIndex: @escaping (Int) -> Void = { _ in }) async throws {
        guard let voice = AVSpeechSynthesisVoice.speechVoices().first(where: {
            $0.language.caseInsensitiveCompare(language) == .orderedSame && !$0.voiceTraits.contains(.isPersonalVoice)
                && (voiceID == nil || $0.identifier == voiceID)
        }) else { throw VoiceFailure("设备上暂时没有本书语言的朗读声音。") }
        let requested = min(max(0, offset), max(0, text.utf16.count - 1))
        let range = Range(NSRange(location: requested, length: 0), in: text)
        let suffix = range.map { String(text[$0.lowerBound...]) } ?? text
        let base = range == nil ? 0 : requested
        let utterance = AVSpeechUtterance(string: suffix)
        utterance.voice = voice
        utterance.volume = volume
        utterance.rate = rate ?? AVSpeechUtteranceDefaultSpeechRate * playbackRate
        let id = ObjectIdentifier(utterance)
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                stop()
                pending = Speech(id: id, continuation: continuation, start: base, onSpeechIndex: onSpeechIndex)
                speaker.speak(utterance)
            }
        } onCancel: {
            Task { @MainActor in self.cancelSpeech(id) }
        }
        try Task.checkCancellation()
    }

    func stop() {
        if let pending { cancelSpeech(pending.id) }
    }

    private func cancelSpeech(_ id: ObjectIdentifier) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        speaker.stopSpeaking(at: .immediate)
        pending.continuation.resume(throwing: CancellationError())
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange,
                                      utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        let offset = characterRange.location
        Task { @MainActor [weak self] in
            guard let self, let pending, pending.id == id else { return }
            pending.onSpeechIndex(pending.start + offset)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        resolve(ObjectIdentifier(utterance), cancelled: false)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        resolve(ObjectIdentifier(utterance), cancelled: true)
    }

    nonisolated private func resolve(_ id: ObjectIdentifier, cancelled: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let pending, pending.id == id else { return }
            self.pending = nil
            if cancelled { pending.continuation.resume(throwing: CancellationError()) }
            else { pending.continuation.resume() }
        }
    }
}
