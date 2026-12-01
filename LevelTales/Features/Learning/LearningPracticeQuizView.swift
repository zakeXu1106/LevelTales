import SwiftUI

struct LearningQuizView: View {
    private enum Feedback: Equatable {
        case ready
        case retry
        case correct
        case revealed
    }

    let story: LearningStory
    let onAnswer: (LearningQuizAnswer) -> Void
    let onComplete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var items: [LearningQuizItem]
    @State private var index = 0
    @State private var rejectedOptions: Set<Int> = []
    @State private var feedback: Feedback = .ready

    init(
        story: LearningStory,
        catalog: LearningCatalog,
        preparedItems: [LearningQuizItem]? = nil,
        onAnswer: @escaping (LearningQuizAnswer) -> Void,
        onComplete: @escaping () -> Void
    ) {
        self.story = story
        self.onAnswer = onAnswer
        self.onComplete = onComplete
        _items = State(initialValue: preparedItems ?? LearningQuizBuilder.fallback(for: story, catalog: catalog))
    }

    var body: some View {
        ScrollView {
            if items.indices.contains(index) {
                question(items[index])
            } else {
                Button("继续") { onComplete() }
                    .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                    .frame(minHeight: 56)
                    .padding(24)
            }
        }
        .navigationTitle("理解题")
        .defaultScrollAnchor(.top)
        .id(index)
        .task(id: autoAdvanceIndex) {
            guard let autoAdvanceIndex else { return }
            let delay = feedback == .revealed ? 7 : 2
            do {
                try await Task.sleep(for: .seconds(delay))
                guard index == autoAdvanceIndex else { return }
                advance()
            } catch {
                return
            }
        }
    }

    private var resolved: Bool { feedback == .correct || feedback == .revealed }

    private var autoAdvanceIndex: Int? { resolved && !voiceOver ? index : nil }

    private func question(_ item: LearningQuizItem) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ProgressView(value: Double(index + 1), total: Double(items.count))
                .accessibilityLabel("第 \(index + 1) 题，共 \(items.count) 题")

            if let word = item.word {
                Text(word)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .accessibilityHidden(true)
            }

            Text(item.question)
                .font(.system(.title2, design: .rounded, weight: .semibold))
                .accessibilityAddTraits(.isHeader)

            ForEach(item.options.indices, id: \.self) { option in
                choice(item, option: option)
            }

            if feedback == .retry || feedback == .revealed {
                evidence(item.evidenceSentence, answer: feedback == .revealed ? item.options[item.correctIndex] : nil)
            }

            if feedback == .correct {
                Label {
                    Text("答对啦！")
                } icon: {
                    Image(systemName: "star.fill")
                        .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                }
                .font(.headline)
                .accessibilityAddTraits(.updatesFrequently)
            }

            if resolved {
                Button(index + 1 == items.count ? "完成" : "下一题") { advance() }
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
            }
        }
        .padding(24)
    }

    private func choice(_ item: LearningQuizItem, option: Int) -> some View {
        let isAnswer = resolved && item.correctIndex == option
        let rejected = rejectedOptions.contains(option)
        return Button {
            select(option, in: item)
        } label: {
            HStack(spacing: 12) {
                Text(item.options[option])
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isAnswer {
                    Image(systemName: "checkmark.circle.fill")
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(SproutButtonStyle(
            color: isAnswer ? .mint : SproutColor.allCases[option % SproutColor.allCases.count],
            wide: true,
            minimumHeight: 58,
            selected: isAnswer
        ))
        .opacity(rejected ? 0.45 : 1)
        .disabled(rejected || resolved)
        .accessibilityAddTraits(isAnswer ? .isSelected : [])
    }

    private func evidence(_ sentence: String, answer: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("看看这一句")
                .font(.headline)
            Text(highlightedPassage(sentence))
                .font(.title3)
            if let answer {
                Text("正确答案是 \(answer)")
                    .font(.headline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.yellow.opacity(0.16), in: .rect(cornerRadius: 16))
    }

    private func highlightedPassage(_ sentence: String) -> AttributedString {
        let passage = LearningReadingText.pages(in: story.paragraphs).first { page in
            page.contains { $0.contains(sentence) }
        }?.joined(separator: " ") ?? sentence
        var result = AttributedString(passage)
        if let range = result.range(of: sentence) {
            result[range].backgroundColor = .yellow.opacity(0.50)
        }
        return result
    }

    private func select(_ option: Int, in item: LearningQuizItem) {
        guard !resolved, !rejectedOptions.contains(option) else { return }
        if option == item.correctIndex {
            feedback = .correct
            onAnswer(LearningQuizAnswer(type: item.type, targetWord: item.word, correct: true))
        } else {
            rejectedOptions.insert(option)
            if rejectedOptions.count == 2 {
                feedback = .revealed
                onAnswer(LearningQuizAnswer(type: item.type, targetWord: item.word, correct: false))
            } else {
                feedback = .retry
            }
        }
    }

    private func advance() {
        guard resolved else { return }
        feedback = .ready
        rejectedOptions.removeAll()
        if index + 1 == items.count {
            onComplete()
        } else {
            index += 1
        }
    }
}
