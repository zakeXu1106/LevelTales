import Combine
import AVFoundation
import SwiftUI

struct LearningPronunciationSections: View {
    let phrases: [LearningPhrase]
    @State private var demonstration = LearningPronunciationPlayer()
    @State private var playbackError: String?
    @Environment(\.scenePhase) private var scenePhase

    private var hasReviewedRecordings: Bool {
        phrases.contains { demonstration.recordings[$0.english] != nil }
    }

    var body: some View {
        Section {
            ForEach(phrases, id: \.self) { phrase in
                VStack(alignment: .leading, spacing: 8) {
                    Text(phrase.english).font(.headline)
                    Text(phrase.chinese).foregroundStyle(.secondary)
                    if let recording = demonstration.recordings[phrase.english] {
                        Button("播放审校录音", systemImage: "play.circle") {
                            playbackError = demonstration.play(recording) ? nil : "暂时无法播放这条审校录音。"
                        }
                        .buttonStyle(.borderless)
                        .accessibilityHint(phrase.chinese)
                        .disabled(scenePhase != .active)
                    }
                    if demonstration.hasSystemVoice {
                        Button("播放设备示范", systemImage: "speaker.wave.2") {
                            playbackError = nil
                            demonstration.speak(phrase.english)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityHint(phrase.chinese)
                        .disabled(scenePhase != .active)
                    }
                }
                .padding(.vertical, 4)
            }
            if hasReviewedRecordings || demonstration.hasSystemVoice {
                Button("停止播放", systemImage: "stop.circle") {
                    demonstration.stop()
                }
            }
            if let playbackError {
                Text(playbackError).foregroundStyle(.secondary)
            }
        } header: {
            Text("常用英语")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if !hasReviewedRecordings {
                    Text("这里暂未收录人工审校的发音录音。")
                }
                if demonstration.hasSystemVoice {
                    Text("设备示范由 Apple 美式英语语音合成。")
                } else {
                    Text("本机暂无可用的 Apple 美式英语语音。")
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { demonstration.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { _ in
            demonstration.stop()
        }
        .onDisappear { demonstration.stop() }
    }
}

/// Teaching playback only uses explicitly reviewed bundled audio or an installed, non-personal Apple voice.
@MainActor
private final class LearningPronunciationPlayer {
    private let speaker = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private let voice: AVSpeechSynthesisVoice?
    let recordings: [String: URL]

    var hasSystemVoice: Bool { voice != nil }

    init() {
        voice = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == "en-US" && !$0.voiceTraits.contains(.isPersonalVoice) }
            .max { $0.quality.rawValue < $1.quality.rawValue }
        recordings = Self.reviewedRecordings(in: .main)
        speaker.usesApplicationAudioSession = false
    }

    func play(_ url: URL) -> Bool {
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: url), player.play() else { return false }
        audioPlayer = player
        return true
    }

    func speak(_ text: String) {
        guard let voice else { return }
        stop()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.85
        speaker.speak(utterance)
    }

    func stop() {
        speaker.stopSpeaking(at: .immediate)
        audioPlayer?.stop()
        audioPlayer = nil
    }

    private struct ReviewedRecording: Decodable {
        let english: String
        let locale: String
        let file: String
        let reviewedBy: String
    }

    // Add reviewed files and a learning-reviewed-pronunciations.json array to the app bundle.
    // Each record matches its exact English phrase to a local filename and identifies its reviewer.
    private static func reviewedRecordings(in bundle: Bundle) -> [String: URL] {
        guard let manifest = bundle.url(forResource: "learning-reviewed-pronunciations", withExtension: "json"),
              let data = try? Data(contentsOf: manifest),
              let records = try? JSONDecoder().decode([ReviewedRecording].self, from: data)
        else { return [:] }

        var recordings: [String: URL] = [:]
        for record in records where record.locale == "en-US" && !record.reviewedBy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard URL(fileURLWithPath: record.file).lastPathComponent == record.file,
                  let audio = bundle.url(forResource: record.file, withExtension: nil) else { continue }
            recordings[record.english] = audio
        }
        return recordings
    }
}
