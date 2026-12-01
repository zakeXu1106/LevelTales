import SwiftUI

struct LearningCurriculumView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var store: LearningStore
    @State private var chosenBand: LearningAgeBand?

    private var profileBand: LearningAgeBand? {
        library.ageMonths.map { LearningAgeBand(months: $0) }
    }

    private var selectedBand: LearningAgeBand? { chosenBand ?? profileBand }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    DailyLearningView(library: library, store: store)
                } label: {
                    Label("今日学习", systemImage: "calendar")
                }
            }

            Section {
                Picker("学习年龄", selection: $chosenBand) {
                    Text(profileBand.map { "档案推荐 · \($0.title)" } ?? "请选择月龄段")
                        .tag(nil as LearningAgeBand?)
                    ForEach(LearningAgeBand.allCases) { band in
                        Text(band.title).tag(Optional(band))
                    }
                }
            } footer: {
                if let selectedBand {
                    Text(selectedBand.guidance)
                } else {
                    Text("选一个月龄段即可浏览。家长可在宝宝档案保存月龄。")
                }
            }

            if let selectedBand {
                let units = LearningCurriculum.units.filter { $0.ageBand == selectedBand }
                ForEach(LearningUnitKind.allCases, id: \.self) { kind in
                    Section(kind.title) {
                        ForEach(units.filter { $0.kind == kind }) { unit in
                            LearningUnitLink(unit: unit, store: store)
                        }
                    }
                }
                NavigationLink {
                    List {
                        LearningPronunciationSections(phrases: uniquePhrases(in: units))
                    }
                    .navigationTitle("标准发音")
                } label: {
                    Label("标准发音", systemImage: "speaker.wave.2")
                }
            }
        }
        .navigationTitle("英语启蒙")
    }

    private func uniquePhrases(in units: [LearningUnit]) -> [LearningPhrase] {
        var seen = Set<String>()
        return units.flatMap(\.phrases).filter { seen.insert($0.english).inserted }
    }
}

struct DailyLearningView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var store: LearningStore
    @State private var day = Date.now
    @Environment(\.scenePhase) private var scenePhase

    private var plannedUnits: [LearningUnit] {
        store.plannedLearningUnitIDs.compactMap { id in
            LearningCurriculum.units.first { $0.id == id }
        }
    }

    private var suggestedUnits: [LearningUnit] {
        guard let months = library.ageMonths else { return [] }
        return LearningCurriculum.suggestions(for: LearningAgeBand(months: months), on: day).filter {
            !store.plannedLearningUnitIDs.contains($0.id)
        }
    }

    var body: some View {
        List {
            if !store.storyLearningFocuses.isEmpty {
                Section("把今天的英语写进故事") {
                    ParentAccessLink("创作学习绘本", systemImage: "wand.and.stars") {
                        StoryStudioView(store: library, learning: store)
                    }
                }
            }
            Section("绘本共读") {
                NavigationLink {
                    DailyPlanView(store: library)
                } label: {
                    Label("查看今日共读计划", systemImage: "books.vertical")
                }
            }

            Section("今日课程与活动") {
                if plannedUnits.isEmpty {
                    Text("今天还没有学习安排。可从下方推荐或英语启蒙添加。")
                        .foregroundStyle(.secondary)
                }
                ForEach(plannedUnits) { unit in
                    LearningUnitLink(unit: unit, store: store)
                        .swipeActions {
                            Button("移出今日", role: .destructive) {
                                store.removeLearningUnitFromPlan(id: unit.id)
                            }
                            .disabled(!store.canStart)
                        }
                }
                if let message = store.message {
                    Text(message).foregroundStyle(.secondary)
                }
            }

            if library.ageMonths == nil {
                Section("按月龄推荐") {
                    Text("请家长在宝宝档案填写月龄，即可查看每日课程和亲子活动推荐。")
                        .foregroundStyle(.secondary)
                }
            } else if !suggestedUnits.isEmpty {
                Section("按月龄推荐") {
                    ForEach(suggestedUnits) { unit in
                        LearningUnitLink(unit: unit, store: store)
                    }
                }
            }
        }
        .navigationTitle("今日学习")
        .onAppear { day = .now }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { day = .now }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            day = .now
        }
    }
}

private struct LearningUnitLink: View {
    let unit: LearningUnit
    @ObservedObject var store: LearningStore

    var body: some View {
        NavigationLink {
            LearningUnitView(unit: unit, store: store)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(unit.title)
                    Text("\(unit.kind.singularTitle) · 约 \(unit.minutes) 分钟")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if store.isActivityComplete(id: unit.id) {
                        Text("今日已完成").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: unit.kind.symbol)
            }
        }
    }
}

struct LearningUnitView: View {
    let unit: LearningUnit
    @ObservedObject var store: LearningStore
    @State private var day = Date.now
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            Section {
                Text(unit.goal)
                Text("\(unit.ageBand.title) · 约 \(unit.minutes) 分钟")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Section(unit.kind == .activity ? "一起做" : "一起练") {
                ForEach(Array(unit.steps.enumerated()), id: \.offset) { index, step in
                    Text("\(index + 1). \(step)")
                }
            }

            LearningPronunciationSections(phrases: unit.phrases)

            Section("今日学习") {
                if store.canStart {
                    if store.plannedLearningUnitIDs.contains(unit.id) {
                        Button("移出今日学习", role: .destructive) {
                            store.removeLearningUnitFromPlan(id: unit.id)
                        }
                    } else {
                        Button("加入今日学习", systemImage: "calendar.badge.plus") {
                            store.planLearningUnit(id: unit.id)
                        }
                        .buttonStyle(SproutButtonStyle(color: .sky, wide: true))
                    }

                    if store.isActivityComplete(id: unit.id) {
                        Label("今日已完成", systemImage: "checkmark.circle.fill")
                    } else {
                        Button("标记完成", systemImage: "checkmark.circle") {
                            store.completeActivity(id: unit.id)
                        }
                        .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                    }
                } else if store.message == nil {
                    Text("学习安排和记录暂不可用。")
                        .foregroundStyle(.secondary)
                }
                if let message = store.message {
                    Text(message).foregroundStyle(.secondary)
                }
            }
            .id(Calendar.current.startOfDay(for: day))
        }
        .navigationTitle(unit.title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { day = .now }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            day = .now
        }
    }
}
