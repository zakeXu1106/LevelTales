import SwiftUI

/// An optional way to revisit a word even after all adventure chapters are complete.
struct AdventureReviewView: View {
    let terms: [AdventureTerm]
    let record: (AdventureQuestion, Bool) -> Bool
    @State private var questions: [AdventureQuestion] = []
    @State private var index = 0
    @State private var solved = false
    @State private var rejected = Set<Int>()
    @State private var message: String?
    @State private var didOpen = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if questions.indices.contains(index) {
                    questionView(questions[index])
                } else {
                    ContentUnavailableView {
                        Label("复习完成", systemImage: "checkmark.seal.fill")
                    } actions: {
                        Button("返回路线地图") { dismiss() }
                            .buttonStyle(SproutButtonStyle(color: .mint))
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: 480).frame(maxWidth: .infinity)
        }
        .navigationTitle("词句复习")
        .onAppear {
            guard !didOpen else { return }
            questions = terms.enumerated().map { offset, term in
                AdventureQuestion.review(term, at: BreakfastLevel.allCases[offset % BreakfastLevel.allCases.count])
            }
            didOpen = true
        }
    }

    private func questionView(_ question: AdventureQuestion) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("第 \(index + 1) 题 / 共 \(questions.count) 题").font(.subheadline).foregroundStyle(.secondary)
            Text(question.prompt).font(.title2.bold())
            AdventureSpeakButton(text: question.modelLine)
            ForEach(question.items.indices, id: \.self) { option in
                Button(question.items[option]) {
                    let correct = option == question.correct
                    guard record(question, correct) else {
                        message = "无法保存本次练习，请重试。"
                        return
                    }
                    message = nil
                    if correct { solved = true }
                    else { rejected.insert(option) }
                }
                .buttonStyle(SproutButtonStyle(color: .sky, wide: true, selected: solved && option == question.correct))
                .disabled(solved || rejected.contains(option))
            }
            if !rejected.isEmpty && !solved { Text(question.hint).font(.callout).foregroundStyle(.secondary) }
            if let message { Text(message).foregroundStyle(.red) }
            if solved {
                Button(index + 1 == questions.count ? "完成复习" : "下一个词", systemImage: "arrow.right") {
                    solved = false
                    rejected = []
                    index += 1
                }
                .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
            }
        }
        .id(question.id)
    }
}
