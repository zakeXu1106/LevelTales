import Combine
import AVFoundation
import SwiftUI

struct LearningPracticeView: View {
    let sentences: [String]
    let contractions: [String: String]
    let rate: Float
    let onComplete: (Bool) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var index = 0
    @State private var recorder = LearningPracticeRecorder()
    @State private var speaker = AVSpeechSynthesizer()

    init(sentences: [String], contractions: [String: String], rate: Float = 0.42,
         onComplete: @escaping (Bool) -> Void) {
        self.sentences = sentences
        self.contractions = contractions
        self.rate = rate
        self.onComplete = onComplete
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if sentences.indices.contains(index) {
                    ProgressView(value: Double(index + 1), total: Double(sentences.count))
                        .accessibilityLabel("第 \(index + 1) 句，共 \(sentences.count) 句")
                    Text(highlightedSentence(sentences[index]))
                        .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20)
                        .background(.quaternary, in: .rect(cornerRadius: 24))
                    recordingControls(sentence: sentences[index])
                    navigationControls
                } else {
                    Button("开始答题") { onComplete(false) }
                        .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                        .frame(minHeight: 56)
                }
            }
            .padding(24)
        }
        .id(index)
        .navigationTitle("跟读")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("跳过跟读") { onComplete(false) }
                    .frame(minHeight: 44)
            }
        }
        .onDisappear { clear() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { clear() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { notification in
            if let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               type == AVAudioSession.InterruptionType.began.rawValue {
                clear()
            }
        }
    }

    @ViewBuilder
    private func recordingControls(sentence: String) -> some View {
        switch recorder.phase {
        case .ready:
            Button {
                speaker.stopSpeaking(at: .immediate)
                recorder.start(target: sentence, contractions: contractions)
            } label: {
                Label("开始录音", systemImage: "mic.fill")
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(SproutButtonStyle(color: .peach, wide: true))
        case .preparing:
            ProgressView("正在准备录音")
                .frame(maxWidth: .infinity, minHeight: 56)
        case .recording:
            Button {
                recorder.stop()
            } label: {
                Label {
                    Text("结束录音")
                } icon: {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
                }
                .frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(SproutButtonStyle(color: .sunshine, wide: true))
        case .analyzing:
            ProgressView("正在听刚才的跟读")
                .frame(maxWidth: .infinity, minHeight: 56)
        case .feedback(.flagged(let flags)) where !flags.isEmpty:
            VStack(alignment: .leading, spacing: 8) {
                Text("听听这些词")
                    .font(.headline)
                ForEach(flags, id: \.wordIndex) { flag in
                    Button {
                        speak(flag.word)
                    } label: {
                        Label(flag.word, systemImage: "speaker.wave.2")
                            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                            .padding(.horizontal, 16)
                    }
                    .buttonStyle(.plain)
                    .background(.yellow.opacity(0.35), in: .rect(cornerRadius: 16))
                }
            }
        case .feedback:
            Label("真棒，读完这一句啦！", systemImage: "star.fill")
                .font(.headline)
                .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                .frame(maxWidth: .infinity, minHeight: 56)
        case .unavailable:
            Text("自己读一遍，再继续下一句。")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 56)
        }
    }

    private var navigationControls: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button("上一句") { move(to: index - 1) }
                .frame(maxWidth: .infinity, minHeight: 56)
                .disabled(index == 0)
            Button(nextTitle) { move(to: index + 1) }
                .frame(maxWidth: .infinity, minHeight: 56)
                .fontWeight(.semibold)
        }
        .buttonStyle(SproutButtonStyle(color: .sky, wide: true))
    }

    private var nextTitle: String {
        if index + 1 == sentences.count { return "开始答题" }
        switch recorder.phase {
        case .feedback, .unavailable:
            return "下一句"
        default:
            return "跳过本句"
        }
    }

    private func move(to next: Int) {
        clear()
        if sentences.indices.contains(next) {
            index = next
        } else if next == sentences.count {
            onComplete(true)
        }
    }

    private func clear() {
        recorder.reset()
        speaker.stopSpeaking(at: .immediate)
    }

    private func speak(_ word: String) {
        speaker.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: word)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = rate
        speaker.speak(utterance)
    }

    private func highlightedSentence(_ sentence: String) -> AttributedString {
        guard case .feedback(.flagged(let flags)) = recorder.phase, !flags.isEmpty else {
            return AttributedString(sentence)
        }
        let flaggedIndices = Set(flags.map(\.wordIndex))
        var result = AttributedString()
        var cursor = sentence.startIndex
        for (offset, range) in LearningReadingText.wordRanges(in: sentence).enumerated()
            where flaggedIndices.contains(offset) {
            result += AttributedString(sentence[cursor..<range.lowerBound])
            var word = AttributedString(sentence[range])
            word.backgroundColor = .yellow.opacity(0.45)
            result += word
            cursor = range.upperBound
        }
        result += AttributedString(sentence[cursor...])
        return result
    }
}
