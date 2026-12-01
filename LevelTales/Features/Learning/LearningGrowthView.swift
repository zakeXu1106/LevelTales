import Charts
import SwiftUI

struct LearningGrowthView: View {
    @ObservedObject var learning: LearningStore
    @ObservedObject var library: LibraryStore
    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var date = Date.now
    @State private var period = LearningGrowthPeriod.week
    @State private var trend = Trend.reading

    private enum Trend: String, CaseIterable, Identifiable {
        case reading = "阅读与共读"
        case vocabulary = "新故事目标词"

        var id: Self { self }
    }

    var body: some View {
        let report = LearningGrowthReport(
            events: learning.growthActivityEvents + library.growthEvents(scope: client.libraryScope),
            period: period,
            now: date
        )
        let current = report.current
        List {
            Section {
                Picker("查看时段", selection: $period) {
                    ForEach(LearningGrowthPeriod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            if current.hasActivity {
                Section("一起学了多少") {
                    LabeledContent("有记录的天数", value: "\(report.activeDays) 天")
                    LabeledContent("分级阅读时长", value: time(current.readingSeconds))
                    LabeledContent("绘本共读时长", value: time(current.sharedReadingSeconds))
                    LabeledContent("完成分级故事", value: "\(current.gradedStories) 篇")
                    LabeledContent("完成绘本共读", value: "\(current.sharedBooks) 次")
                }
                Section {
                    Picker("趋势内容", selection: $trend) {
                        ForEach(Trend.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch trend {
                    case .reading:
                        if current.readingSeconds > 0 || current.sharedReadingSeconds > 0 {
                            readingChart(report.days)
                        } else {
                            Text("这个时段还没有记录到阅读时长。").foregroundStyle(.secondary)
                        }
                    case .vocabulary:
                        if current.newWords > 0 {
                            wordChart(report.days)
                        } else {
                            Text("这个时段还没有新词记录。").foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("每天的记录")
                }
                Section("英语练习") {
                    LabeledContent("完成启蒙课程", value: "\(current.courses) 次")
                    LabeledContent("完成场景练习", value: "\(current.scenes) 次")
                    LabeledContent("完成亲子活动", value: "\(current.activities) 次")
                    LabeledContent("新故事目标词", value: "\(current.newWords) 个")
                    LabeledContent("理解题答题记录", value: "\(current.quizAnswers) 次")
                    if current.quizAnswers > 0 {
                        LabeledContent("答对记录", value: "\(current.correctQuizAnswers) 次")
                    }
                }
                if report.previous.hasActivity {
                    Section {
                        LabeledContent("有记录的天数", value: "\(report.previousActiveDays) 天")
                        LabeledContent("分级阅读时长", value: time(report.previous.readingSeconds))
                        LabeledContent("绘本共读时长", value: time(report.previous.sharedReadingSeconds))
                        LabeledContent("新故事目标词", value: "\(report.previous.newWords) 个")
                    } header: {
                        Text("此前 \(period.rawValue) 天")
                    }
                }
            } else {
                Section {
                    ContentUnavailableView {
                        Label("这个时段还没有学习记录", systemImage: "leaf")
                    } description: {
                        Text("一起读一本书或完成一项英语练习后，就能在这里看到记录。")
                    }
                }
            }

            Section("记录说明") {
                if let months = library.ageMonths, months < 24 {
                    Text("低月龄宝宝可以由家长带着共读。一起听、看和回应，也是亲子交流。")
                }
                Text("仅统计本机记录。共读时长从新版开始按日记录，旧版累计时长仍可在共读记录查看。")
                Text("目标词按首次列入新故事的日期统计。答题次数包含重复练习。")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .navigationTitle("成长趋势")
        .onAppear { date = .now }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { date = .now }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            date = .now
        }
    }

    private func readingChart(_ days: [LearningGrowthReport.Day]) -> some View {
        Chart(days) { day in
            BarMark(
                x: .value("日期", day.date, unit: .day),
                y: .value("分钟", day.metrics.readingSeconds / 60)
            )
            .foregroundStyle(by: .value("阅读类型", "分级阅读"))
            .accessibilityLabel(Text("分级阅读，\(day.date.formatted(date: .abbreviated, time: .omitted))"))
            .accessibilityValue(Text(time(day.metrics.readingSeconds)))

            BarMark(
                x: .value("日期", day.date, unit: .day),
                y: .value("分钟", day.metrics.sharedReadingSeconds / 60)
            )
            .foregroundStyle(by: .value("阅读类型", "绘本共读"))
            .accessibilityLabel(Text("绘本共读，\(day.date.formatted(date: .abbreviated, time: .omitted))"))
            .accessibilityValue(Text(time(day.metrics.sharedReadingSeconds)))
        }
        .chartForegroundStyleScale(["分级阅读": Color.indigo, "绘本共读": Color.teal])
        .chartXAxis { dateAxis }
        .chartYAxisLabel("分钟")
        .frame(height: 170)
    }

    private func wordChart(_ days: [LearningGrowthReport.Day]) -> some View {
        Chart(days) { day in
            BarMark(
                x: .value("日期", day.date, unit: .day),
                y: .value("词汇数", day.metrics.newWords)
            )
            .foregroundStyle(Color.indigo)
            .accessibilityLabel(Text(day.date.formatted(date: .abbreviated, time: .omitted)))
            .accessibilityValue(Text("\(day.metrics.newWords) 个"))
        }
        .chartXAxis { dateAxis }
        .chartYAxisLabel("词汇数")
        .frame(height: 170)
    }

    private var dateAxis: some AxisContent {
        AxisMarks(values: .stride(by: .day, count: period == .week ? 2 : 7)) {
            AxisGridLine()
            AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
        }
    }

    private func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0 分钟" }
        if seconds < 1 { return "不足 1 秒" }
        let whole = Int(min(seconds, Double(Int32.max)))
        if whole < 60 { return "\(whole) 秒" }
        let minutes = whole / 60
        if minutes < 60 { return "\(minutes) 分钟" }
        return "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    }
}
