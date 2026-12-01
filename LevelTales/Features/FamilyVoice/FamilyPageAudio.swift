import AVFoundation
import Foundation

private struct PageManifest: Decodable {
    struct Track: Decodable { let pageNo: Int; let durationMs: Int }
    let editionId: String
    let pages: [Track]
}

/// Plays at most one authorized fragment at a time. A revoked source fails on the next request.
@MainActor
final class FamilyPageAudio {
    private var player: AVAudioPlayer?

    func play(edition: String, page: Int, from position: Double, progress: (Double) -> Void) async throws {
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
        let start = (position.isFinite && position >= 0 && position < duration) ? position : 0
        var offset = Int(start * Double(format.sampleRate)) * 2
        while offset < format.byteCount {
            try Task.checkCancellation()
            let count = min(format.sampleRate, format.byteCount - offset)
            let from = format.start + offset
            let pcm = try await client.segment(audioPath, from: from, to: from + count - 1)
            guard pcm.count == count else { throw VoiceFailure("音轨不完整，请重新生成。") }
            try Task.checkCancellation()
            let piece = try AVAudioPlayer(data: format.wav(containing: pcm))
            player = piece
            defer { if player === piece { player = nil } }
            let segmentStart = Double(offset) / Double(format.bytesPerSecond)
            guard piece.play() else { throw VoiceFailure("无法开始播放。") }
            while piece.isPlaying {
                try Task.checkCancellation()
                progress(segmentStart + piece.currentTime)
                try await Task.sleep(for: .milliseconds(50))
            }
            try Task.checkCancellation()
            offset += count
            progress(Double(offset) / Double(format.bytesPerSecond))
        }
    }

    func stop() {
        player?.stop()
        player = nil
    }
}

/// Resolves only on natural completion or cancellation, so stop and interruption never turn a page.
@MainActor
final class DevicePageNarrator: NSObject, AVSpeechSynthesizerDelegate {
    private let speaker = AVSpeechSynthesizer()
    private var pending: (id: ObjectIdentifier, continuation: CheckedContinuation<Void, Error>)?

    override init() {
        super.init()
        speaker.delegate = self
        speaker.usesApplicationAudioSession = true
    }

    func speak(_ text: String, language: String) async throws {
        guard let voice = AVSpeechSynthesisVoice.speechVoices().first(where: {
            $0.language.caseInsensitiveCompare(language) == .orderedSame && !$0.voiceTraits.contains(.isPersonalVoice)
        }) else { throw VoiceFailure("设备上暂时没有本书语言的朗读声音。") }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stop()
            pending = (ObjectIdentifier(utterance), continuation)
            speaker.speak(utterance)
        }
    }

    func stop() {
        if let pending {
            self.pending = nil
            pending.continuation.resume(throwing: CancellationError())
        }
        speaker.stopSpeaking(at: .immediate)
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
