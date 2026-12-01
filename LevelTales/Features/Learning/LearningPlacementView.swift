import AVFoundation
import SwiftUI

@MainActor
struct LearningPlacementView: View {
    @ObservedObject var store: LearningStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var engine = LearningPlacementEngine()
    @State private var speech = AVSpeechSynthesizer()
    @State private var choices: [Int] = []
    @State private var preparedQuestionID: String?
    @State private var selectedChoice: Int?
    @State private var advanceTask: Task<Void, Never>?

    var body: some View {
        Group {
            if let result = engine.result {
                resultScreen(result)
            } else if let question = engine.currentQuestion {
                questionScreen(question)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("退出") { dismiss() }
            }
        }
        .onChange(of: engine.currentQuestion?.id, initial: true) {
            prepareQuestion()
        }
        .onDisappear {
            advanceTask?.cancel()
            speech.stopSpeaking(at: .immediate)
        }
    }

    private func questionScreen(_ question: LearningPlacementQuestion) -> some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("第 \(engine.answers.count + 1) / \(LearningPlacementEngine.maxAnswers) 题")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    ProgressView(value: Double(engine.answers.count + 1), total: Double(LearningPlacementEngine.maxAnswers))
                        .accessibilityHidden(true)
                }
                VStack(spacing: 12) {
                    Text(instruction(for: question.type))
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    if question.type != .audioToImage {
                        Text(question.promptText)
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                            .environment(\.locale, Locale(identifier: "en_US"))
                    }
                    if question.promptAudio || question.type == .audioToImage {
                        Button { speak(question.promptText) } label: {
                            Label("播放发音", systemImage: "speaker.wave.2.fill")
                                .frame(minHeight: 56)
                        }
                        .buttonStyle(SproutButtonStyle(color: .sky))
                    }
                }
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(22)
                .background(.background, in: RoundedRectangle(cornerRadius: 22))

                let columns = question.options.allSatisfy { $0.image != nil }
                    ? [GridItem(.adaptive(minimum: 110), spacing: 12)] : [GridItem(.flexible())]
                let visibleChoices = preparedQuestionID == question.id ? choices : []
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(visibleChoices, id: \.self) { index in
                        let option = question.options[index]
                        Button { choose(index) } label: {
                            if let image = option.image {
                                Text(image)
                                    .font(.system(size: 49))
                                    .minimumScaleFactor(0.5)
                                    .lineLimit(1)
                                    .accessibilityLabel(option.accessibilityText ?? image)
                            } else {
                                Text(option.text ?? "")
                                    .font(.title2.weight(.semibold))
                                    .environment(\.locale, Locale(identifier: "en_US"))
                            }
                        }
                        .buttonStyle(SproutButtonStyle(
                            color: SproutColor.allCases[index % SproutColor.allCases.count],
                            wide: true,
                            minimumHeight: 80,
                            selected: selectedChoice == index
                        ))
                        .disabled(selectedChoice != nil)
                    }
                }
            }
            .frame(maxWidth: 580)
            .padding(22)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("英语定级")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func resultScreen(_ level: LearningLevel) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 50))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text("推荐级别")
                    .font(.title2.weight(.semibold))
                Text(level.label)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                Text(level.alignment)
                Text("参考词汇量 \(level.vocabularyRange)")
                    .foregroundStyle(.secondary)

                if let message = store.message { Text(message).foregroundStyle(.red) }

                Button("开始阅读") { _ = confirm(level) }
                    .buttonStyle(SproutButtonStyle(color: .mint))
                    .controlSize(.large)
                    .padding(.top, 12)
                ParentAccessLink("手动调整", systemImage: "slider.horizontal.3") {
                    LearningPlacementOverride(store: store, recommendedLevel: level, confirm: confirm)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 480)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("定级结果")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func instruction(for kind: LearningPlacementQuestion.Kind) -> String {
        switch kind {
        case .wordToImage: "看单词，选图片"
        case .audioToImage: "听一听，选图片"
        case .sentenceComp: "读一读，选答案"
        }
    }

    private func prepareQuestion() {
        speech.stopSpeaking(at: .immediate)
        selectedChoice = nil
        guard let question = engine.currentQuestion else {
            preparedQuestionID = nil
            return
        }
        if question.type == .audioToImage { speak(question.promptText) }
        choices = Array(question.options.indices).shuffled()
        preparedQuestionID = question.id
    }

    private func choose(_ index: Int) {
        selectedChoice = index
        advanceTask = Task {
            do {
                if !reduceMotion { try await Task.sleep(for: .milliseconds(160)) }
                guard !Task.isCancelled else { return }
                engine.answer(index)
            } catch is CancellationError {
                return
            } catch {
                return
            }
        }
    }

    private func confirm(_ level: LearningLevel) -> Bool {
        guard store.setLevel(level) else { return false }
        dismiss()
        return true
    }

    private func speak(_ text: String) {
        speech.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = 0.42
        speech.speak(utterance)
    }
}

@MainActor
private struct LearningPlacementOverride: View {
    @ObservedObject var store: LearningStore
    let recommendedLevel: LearningLevel
    let confirm: (LearningLevel) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var selected: LearningLevel?

    var body: some View {
        List {
            if let message = store.message { Text(message).foregroundStyle(.red) }
            ForEach(LearningLevel.allCases) { level in
                Button {
                    selected = level
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(level.label) · \(level.alignment)")
                            .font(.headline)
                        Text(level.vocabularyRange)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityAddTraits(level == recommendedLevel ? .isSelected : [])
            }
        }
        .navigationTitle("手动调整级别")
        .confirmationDialog("确认阅读级别", isPresented: Binding(
            get: { selected != nil },
            set: { if !$0 { selected = nil } }
        ), titleVisibility: .visible) {
            if let level = selected {
                Button("选择 \(level.label)") {
                    if confirm(level) { dismiss() }
                }
            }
            Button("取消", role: .cancel) { selected = nil }
        } message: {
            Text("阅读级别会影响故事难度。")
        }
    }
}
