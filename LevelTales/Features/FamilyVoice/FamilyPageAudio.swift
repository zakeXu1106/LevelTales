import AVFoundation
import SwiftUI

private struct PageManifest: Decodable {
    struct Track: Decodable { let pageNo: Int; let durationMs: Int }
    let editionId: String
    let pages: [Track]
}

struct FamilyPageAudio: View {
    let bookID: UUID
    let versionID: UUID
    let pageNumber: Int
    @Binding var position: Double
    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @State private var playback: Task<Void, Never>?
    @State private var player: AVAudioPlayer?
    @State private var playbackID = UUID()
    @State private var segmentStart = 0.0
    @State private var problem: String?
    private var edition: String? { client.edition(bookID, versionID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let edition {
                Button {
                    if playback != nil { stop() } else { play(edition) }
                } label: {
                    Label(playback == nil ? "播放本页家庭音轨" : "暂停", systemImage: playback == nil ? "play.fill" : "pause.fill")
                }.buttonStyle(.borderedProminent)
                Text("家庭服务测试音效").font(.caption).foregroundStyle(.secondary)
            } else {
                Label("本页暂无可用家庭音轨", systemImage: "speaker.slash").foregroundStyle(.secondary)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
        }
        .onChange(of: client.generation) { stop(); problem = nil }
        .onChange(of: client.editionChange) { stop(); position = 0 }
        .onChange(of: phase) { _, value in if value != .active { stop() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in stop() }
        .onDisappear { stop() }
    }

    private func play(_ edition: String) {
        guard playback == nil, phase == .active else { return }
        problem = nil
        let id = UUID()
        playbackID = id
        playback = Task {
            defer {
                if playbackID == id { playback = nil; player = nil }
            }
            do {
                let path = "/editions/" + edition
                let manifest = try await client.decode(PageManifest.self, path + "/manifest")
                guard manifest.editionId == edition, manifest.pages.contains(where: { $0.pageNo == pageNumber && $0.durationMs > 0 }) else {
                    throw VoiceFailure("当前页面没有可播放的音轨。")
                }
                let audioPath = path + "/pages/" + String(pageNumber) + "/audio"
                let header = try await client.segment(audioPath, from: 0, to: 4095)
                let format = try VoicePCM(prefix: header)
                let duration = Double(format.byteCount) / Double(format.bytesPerSecond)
                let start = (position.isFinite && position >= 0 && position < duration) ? position : 0
                var offset = Int(start * Double(format.sampleRate)) * 2
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio)
                try session.setActive(true)
                // One half-second fragment in memory. Each subsequent range is reauthorized.
                while offset < format.byteCount {
                    try Task.checkCancellation()
                    let count = min(format.sampleRate / 2 * 2, format.byteCount - offset)
                    let from = format.start + offset
                    let pcm = try await client.segment(audioPath, from: from, to: from + count - 1)
                    guard pcm.count == count else { throw VoiceFailure("音轨不完整，请重新生成。") }
                    try Task.checkCancellation()
                    let piece = try AVAudioPlayer(data: format.wav(containing: pcm))
                    player = piece
                    segmentStart = Double(offset) / Double(format.bytesPerSecond)
                    guard piece.play() else { throw VoiceFailure("无法开始播放。") }
                    while piece.isPlaying {
                        position = segmentStart + piece.currentTime
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    try Task.checkCancellation()
                    offset += count
                    position = Double(offset) / Double(format.bytesPerSecond)
                    player = nil
                }
                position = 0
            } catch is CancellationError {} catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func stop() {
        playbackID = UUID()
        playback?.cancel()
        playback = nil
        if let player {
            if player.isPlaying { position = segmentStart + player.currentTime }
            player.stop()
        }
        player = nil
    }
}
