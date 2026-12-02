import SwiftUI

struct AdventureLearningReport: View {
    let progress: AdventureProgress
    let level: Int?
    var ageBand: LearningAgeBand? = nil

    private var together: Bool { ageBand == .infant || ageBand == .toddler }

    private var practicedWords: [AdventureTerm] {
        AdventureTerm.allCases.filter { term in
            let skill = progress.skill(for: term)
            return skill.correctCount > 0 || skill.missedCount > 0
        }
    }

    private var reviewedWords: [AdventureTerm] {
        practicedWords.filter { term in
            let skill = progress.skill(for: term)
            return skill.missedCount > 0 && skill.correctCount > 0 && !skill.pendingReview
        }
    }

    var body: some View {
        List {
            Section("学习路线") {
                if let next = progress.next {
                    LabeledContent("下一关", value: next.title)
                    LabeledContent("下一关玩法", value: together ? "亲子陪伴" : progress.plan(for: next, readingLevel: level).tier.label)
                } else {
                    LabeledContent("任务玩法", value: together ? "亲子陪伴" : progress.tier(readingLevel: level).label)
                }
                if let level, (1...6).contains(level) {
                    LabeledContent("当前英语级别", value: "L\(level)")
                } else {
                    LabeledContent("家长填写的英语基础", value: progress.experience.label)
                }
                ProgressView(value: Double(progress.completedCount), total: Double(BreakfastLevel.allCases.count)) {
                    Text("已完成 \(progress.completedCount) / \(BreakfastLevel.allCases.count) 关")
                }
                .tint(.teal)
            }

            Section("章节目标") {
                ForEach(AdventureChapter.allCases) { chapter in
                    NavigationLink {
                        AdventureChapterReport(chapter: chapter, progress: progress)
                    } label: {
                        chapterSummary(chapter)
                    }
                }
            }

            Section {
                if progress.needsReview.isEmpty {
                    Text(practicedWords.isEmpty ? "有作答记录后，这里会显示需要复练的词句。" : "目前没有待复练的词句。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(progress.needsReview) { term in
                        termRow(term)
                    }
                }
            } header: {
                Text("待复练")
            } footer: {
                if !progress.needsReview.isEmpty {
                    Text(progress.next == nil || together ? "可以从章节地图重新打开已完成的关卡复练。"
                                              : "后续适合的关卡会继续安排这些词句。")
                }
            }

            if !reviewedWords.isEmpty {
                Section {
                    ForEach(reviewedWords) { term in
                        termRow(term)
                    }
                } header: {
                    Text("已复练正确")
                } footer: {
                    Text("这些词句曾经答错，后来在复练中答对。")
                }
            }
        }
        .navigationTitle("闯关报告")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func chapterSummary(_ chapter: AdventureChapter) -> some View {
        let completed = chapter.levels.filter(progress.isComplete).count
        return Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(chapter.title)
                Text("已完成 \(completed) / \(chapter.levels.count) 关")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: chapter.icon)
                .foregroundStyle(.teal)
        }
        .padding(.vertical, 3)
    }

    private func termRow(_ term: AdventureTerm) -> some View {
        let skill = progress.skill(for: term)
        return VStack(alignment: .leading, spacing: 4) {
            Text(term.english)
                .font(.headline)
            Text(term.chinese)
                .foregroundStyle(.secondary)
            Text("答对 \(skill.correctCount) 次 · 答错 \(skill.missedCount) 次")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let date = skill.lastAttempt {
                Text("最近作答 · \(date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct AdventureChapterReport: View {
    let chapter: AdventureChapter
    let progress: AdventureProgress

    var body: some View {
        List {
            Section("学习目标") {
                ForEach(chapter.levels) { task in
                    VStack(alignment: .leading, spacing: 5) {
                        LabeledContent(task.title, value: status(task))
                        Text(task.target.english)
                            .font(.subheadline.weight(.semibold))
                        Text(task.target.chinese)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let completed = progress.milestones?.first(where: { $0.level == task }) {
                            Text("完成于 \(completed.date.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
            if chapter.levels.allSatisfy(progress.isComplete) {
                Section("章节奖励") {
                    Label(chapter.reward, systemImage: "star.circle")
                }
            }
        }
        .navigationTitle(chapter.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func status(_ task: BreakfastLevel) -> String {
        if progress.isComplete(task) { return "已完成" }
        return progress.canOpen(task) ? "可挑战" : "待解锁"
    }
}
