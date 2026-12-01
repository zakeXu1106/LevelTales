import Charts
import FoundationModels
import SwiftUI

struct LearningReportView: View {
    @ObservedObject var store: LearningStore
    @State private var wordFilter = VocabularyFilter.all
    @State private var loading = false
    @State private var promotion: LearningLevel?

    private var totalWords: Int { store.wordsForLevel.count }
    private var progress: Double { totalWords == 0 ? 0 : Double(store.seenCountForLevel) / Double(totalWords) }
    private var mastery: Double { totalWords == 0 ? 0 : Double(store.masteredCount) / Double(totalWords) }
    private enum VocabularyFilter: String, CaseIterable {
        case all = "全部", reviewing = "待复习", mastered = "已掌握"
    }
    private var completedThisWeek: [LearningSession] {
        let week = store.weekCalendar.dateInterval(of: .weekOfYear, for: .now)
        return store.sessions.filter { item in
            item.completedAt.map { week?.contains($0) == true } ?? false
        }
    }

    var body: some View {
        List {
            Section("英语级别") {
                LabeledContent("当前级别", value: store.level?.label ?? "尚未定级")
                if totalWords > 0 {
                    ProgressView(value: progress) {
                        Text("已学习 \(store.seenCountForLevel) / \(totalWords) 词 · 已掌握 \(store.masteredCount) 词")
                    }
                }
                if mastery >= 0.8, let level = store.level,
                   let next = LearningLevel(rawValue: level.rawValue + 1) {
                    Button("查看晋升到 \(next.label)") { promotion = next }
                }
            }
            Section("本周学习") {
                LabeledContent("新增词汇", value: "\(store.weeklyWords) 个")
                LabeledContent("阅读时长", value: "\(Int(store.weeklySeconds / 60)) 分钟")
                LabeledContent("读完故事", value: "\(completedThisWeek.count) 篇")
                if store.weeklySeconds > 0 {
                    Chart(store.weeklyMinutesByDay, id: \.date) { day in
                        BarMark(x: .value("日期", day.date, unit: .day),
                                y: .value("阅读分钟", day.minutes))
                            .foregroundStyle(.green)
                    }
                    .frame(height: 120)
                    .accessibilityLabel("本周每天的阅读分钟数")
                }
                if store.weeklyWords > 0 {
                    Chart(store.weeklyMinutesByDay, id: \.date) { day in
                        BarMark(x: .value("日期", day.date, unit: .day),
                                y: .value("新词数", day.newWords))
                            .foregroundStyle(.indigo)
                    }
                    .frame(height: 100)
                    .accessibilityLabel("本周每天首次学习的词汇数")
                }
                if let weeklySummary = store.weeklySummary {
                    Text(weeklySummary)
                    Text(store.hasCurrentWeeklySummary ? "本周 AI 摘要" : "上次 AI 摘要")
                        .font(.caption).foregroundStyle(.secondary)
                } else if loading {
                    ProgressView("正在生成本周摘要")
                }
            }
            Section("最近阅读") {
                ForEach(Array(store.sessions.prefix(5))) { session in
                    if let story = store.stories.first(where: { $0.id == session.storyID }) {
                        NavigationLink {
                            List {
                                Section(story.level.label) {
                                    ForEach(Array(story.paragraphs.enumerated()), id: \.offset) { entry in
                                        Text(entry.element)
                                    }
                                }
                                Button("以后不再推荐这篇", role: .destructive) { store.hide(story.id) }
                                    .disabled(store.hiddenStoryIDs.contains(story.id))
                            }.navigationTitle(story.title)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(story.title)
                                Text("\(story.level.label) · \(story.newWords.count) 个目标词 · \(session.updatedAt.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if store.sessions.isEmpty { Text("完成第一次英语阅读后，这里会显示记录。") }
            }
            NavigationLink("本级词汇与复习状态") { vocabulary }
            NavigationLink("学习设置") { LearningSettingsView(store: store) }
            if let message = store.message { Text(message).foregroundStyle(.red) }
        }
        .navigationTitle("英语学习报告")
        .task {
            if Calendar.current.component(.weekday, from: .now) == 1,
               !store.hasCurrentWeeklySummary, store.weeklySeconds > 0, SystemLanguageModel.default.isAvailable {
                await summarize()
            }
        }
        .alert("确认晋升级别？", isPresented: Binding(
            get: { promotion != nil }, set: { if !$0 { promotion = nil } }
        ), presenting: promotion) { level in
            Button("晋升到 \(level.label)") { store.setLevel(level); promotion = nil }
            Button("取消", role: .cancel) { promotion = nil }
        } message: { level in
            Text("后续故事将使用 \(level.alignment) 的词汇和句型。")
        }
    }

    private var vocabulary: some View {
        List {
            Picker("词汇状态", selection: $wordFilter) {
                ForEach(VocabularyFilter.allCases, id: \.self) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }.pickerStyle(.segmented)
            let words = store.seenWords.filter { word in
                let mastered = store.wordRecord(for: word.lemma)?.mastered == true
                return wordFilter == .all || (wordFilter == .mastered ? mastered : !mastered)
            }
            if words.isEmpty { Text("这一组还没有词汇记录。") }
            ForEach(words, id: \.lemma) { word in
                LabeledContent {
                    if let record = store.wordRecord(for: word.lemma) {
                        if record.mastered {
                            Text("已掌握")
                        } else if let date = record.dueAt {
                            Text("复习 · \(date.formatted(date: .abbreviated, time: .omitted))")
                        }
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text(word.lemma)
                        Text([word.phonetic, word.zh].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                    }
                }
            }
        }.navigationTitle("词汇进度")
    }

    @MainActor
    private func summarize() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let dataRevision = store.dataRevision
        let facts = "本周新增词汇 \(store.weeklyWords) 个，阅读 \(Int(store.weeklySeconds / 60)) 分钟，读完 \(completedThisWeek.count) 篇故事。当前级别 \(store.level?.label ?? "未定级")，本级已学习 \(store.seenCountForLevel) 词，掌握 \(store.masteredCount) 词。"
        do {
            let session = LanguageModelSession(instructions: "仅使用给定的数字，写三到五句简体中文家长学习摘要。禁止推断孩子年龄、健康、成绩和身份。")
            let response = try await session.respond(to: facts)
            guard !Task.isCancelled, dataRevision == store.dataRevision else { return }
            store.saveWeeklySummary(String(response.content.prefix(240)))
        } catch {
            // Aggregate statistics remain available when a summary cannot be generated.
        }
    }
}

private struct LearningSettingsView: View {
    @ObservedObject var store: LearningStore
    @State private var nickname = ""
    @State private var slower = false
    @State private var limit = 0
    @State private var selection: LearningLevel?
    @State private var confirmLevel = false
    @State private var speechAvailable: Bool?
    @State private var confirmClear = false
    @State private var clearAnswer = ""
    @State private var challenge = [7, 4]

    var body: some View {
        Form {
            Section("阅读偏好") {
                TextField("昵称，仅在本机显示", text: $nickname)
                Toggle("慢速朗读", isOn: $slower)
                Picker("每日阅读时长", selection: $limit) {
                    Text("不限").tag(0)
                    ForEach([15, 30, 45], id: \.self) { Text("\($0) 分钟").tag($0) }
                }
                Button("保存偏好") {
                    store.updateSettings(nickname: nickname, slow: slower, dailyLimit: limit)
                }
            }
            if speechAvailable == false {
                Section("英语跟读") {
                    Text("这台设备还无法使用离线英语识别。可以继续阅读和答题。")
                        .foregroundStyle(.secondary)
                }
            }
            Section("定级") {
                Picker("英语级别", selection: $selection) {
                    Text("选择等级").tag(nil as LearningLevel?)
                    ForEach(LearningLevel.allCases) { level in
                        Text("\(level.label) · \(level.alignment)").tag(Optional(level))
                    }
                }
                Button("应用新级别") { confirmLevel = true }
                    .disabled(selection == nil || selection == store.level)
            }
            Section("本机数据") {
                Button("清除英语学习数据", role: .destructive) {
                    challenge = [Int.random(in: 3...9), Int.random(in: 2...9)]
                    clearAnswer = ""
                    confirmClear = true
                }
            }
            if let message = store.message { Text(message).foregroundStyle(.red) }
        }
        .navigationTitle("学习设置")
        .task { speechAvailable = await LearningPracticeRecorder.isAvailable() }
        .onAppear {
            nickname = store.nickname
            slower = store.slowSpeech
            limit = store.dailyLimit ?? 0
            selection = store.level
        }
        .confirmationDialog("更改级别会影响今后生成的故事难度。", isPresented: $confirmLevel, titleVisibility: .visible) {
            Button("确认改级") { if let selection { store.setLevel(selection) } }
        }
        .sheet(isPresented: $confirmClear) {
            NavigationStack {
                Form {
                    Text("此操作会清除本机的分级故事、计划、练习成绩和词汇记录。现有绘本与共读记录可继续使用。")
                    TextField("\(challenge[0]) + \(challenge[1]) = ?", text: $clearAnswer)
                        .keyboardType(.numberPad)
                    Button("确认清除学习数据", role: .destructive) {
                        if store.clearLearning() {
                            LearningReadingDefinition.clear()
                            nickname = ""
                            slower = false
                            limit = 0
                            selection = nil
                            confirmClear = false
                        }
                    }
                    .disabled(Int(clearAnswer) != challenge.reduce(0, +))
                    if let message = store.message { Text(message).foregroundStyle(.red) }
                }
                .navigationTitle("核对并清除")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { confirmClear = false }
                    }
                }
            }
        }
    }
}
