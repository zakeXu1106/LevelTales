import Combine
import AVFoundation
import Foundation
import FoundationModels
import SwiftUI
import UIKit

struct LearningReadingHome: View {
    @ObservedObject var store: LearningStore
    @ObservedObject var purchase: LearningPurchases
    @Environment(\.scenePhase) private var phase
    @State private var choosingTheme = false
    @State private var visible = false
    @State private var story: LearningStory?
    @State private var request: LearningPurchases.GenerationReservation?
    @State private var generation: Task<Void, Never>?
    @State private var deadline: Task<Void, Never>?
    @State private var preparing = false
    @State private var attemptedExhaustedTheme = false
    @State private var notice: String?
    private let catalog = LearningCatalog.shared

    private var visibleStories: [LearningStory] {
        store.stories.filter { !store.hiddenStoryIDs.contains($0.id) }
    }

    private var continueStory: LearningStory? {
        store.sessions.lazy.filter { $0.completedAt == nil }.compactMap { session in
            visibleStories.first { $0.id == session.storyID }
        }.first
    }

    var body: some View {
        Group {
            if let level = store.level {
                if request != nil {
                    waiting
                } else if choosingTheme {
                    if !store.canStart {
                        ContentUnavailableView {
                            if store.remainingMinutes == 0 {
                                Label("今天读得很多啦，明天再来", systemImage: "moon.stars")
                            } else {
                                Label(store.message ?? "故事暂时无法打开", systemImage: "book.closed")
                            }
                        } actions: {
                            Button("返回故事首页") { choosingTheme = false }
                        }
                    } else {
                        themes(level: level)
                    }
                } else {
                    home(level: level)
                }
            } else {
                ContentUnavailableView {
                    Label("找到适合你的故事", systemImage: "character.book.closed")
                } description: {
                    Text("先做英语定级，就能开始读故事。")
                } actions: {
                    NavigationLink("开始定级") { LearningPlacementView(store: store) }
                        .buttonStyle(SproutButtonStyle(color: .mint))
                }
            }
        }
        .navigationTitle(choosingTheme && request == nil ? "选故事主题" : "分级英语阅读")
        .navigationDestination(item: $story) { selected in
            LearningReader(store: store, story: selected, catalog: catalog) {
                story = nil
                choosingTheme = false
            }
        }
        .onAppear { visible = true }
        .onDisappear {
            visible = false
            cancelGeneration()
        }
        .onChange(of: phase) { _, next in
            if next == .background { cancelGeneration() }
        }
    }

    private func home(level: LearningLevel) -> some View {
        List {
            Section {
                Text(store.nickname.isEmpty ? "你好，今天想读什么？" : "你好，\(store.nickname)！")
                    .font(.title.weight(.semibold))
                LabeledContent("阅读级别", value: level.label)
                Button {
                    attemptedExhaustedTheme = false
                    choosingTheme = true
                } label: {
                    Label("今日故事", systemImage: "book.fill")
                }
                if let continueStory {
                    Button {
                        story = continueStory
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("继续读").font(.headline)
                            Text(continueStory.title).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !visibleStories.isEmpty {
                Section("我的故事") {
                    ForEach(visibleStories) { item in
                        Button {
                            story = item
                        } label: {
                            LabeledContent(item.title, value: item.level.label)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func themes(level: LearningLevel) -> some View {
        if !attemptedExhaustedTheme || purchase.hasGenerationAllowance {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Button {
                        choosingTheme = false
                        notice = nil
                    } label: {
                        Label("返回故事首页", systemImage: "chevron.left")
                    }
                    if let notice { Text(notice).font(.callout) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 14)], spacing: 14) {
                        ForEach(catalog.themes) { theme in
                            Button {
                                Task { await start(level: level, theme: theme) }
                            } label: {
                                VStack(spacing: 8) {
                                    Image(systemName: theme.symbol)
                                        .font(.title2)
                                        .foregroundStyle(.teal)
                                        .accessibilityHidden(true)
                                    Text(theme.en).font(.headline)
                                    Text(theme.zh).font(.subheadline).foregroundStyle(.secondary)
                                }
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, minHeight: 108)
                                .padding(6)
                                .background(.teal.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
                            }
                            .buttonStyle(SproutButtonStyle(color: .lilac, wide: true, minimumHeight: 86))
                            .accessibilityAddTraits(.isButton)
                            .disabled(preparing)
                        }
                    }
                }
                .padding()
            }
        } else {
            ContentUnavailableView {
                Label("今天的故事已经读完啦，明天再来", systemImage: "moon.stars")
            } actions: {
                Button("返回故事首页") { choosingTheme = false }
                ParentAccessLink("让爸爸妈妈点这里", systemImage: "person.2") {
                    LearningPurchaseView(purchase: purchase)
                }
            }
        }
    }

    private var waiting: some View {
        VStack(spacing: 20) {
            Image(systemName: "book.pages")
                .font(.system(size: 55))
                .foregroundStyle(.teal)
                .symbolEffect(.pulse)
                .accessibilityHidden(true)
            ProgressView("正在为你写故事…")
            Button("返回选主题") { cancelGeneration() }
        }
        .padding()
    }

    private func start(level: LearningLevel, theme: LearningTheme) async {
        guard !preparing, request == nil, choosingTheme, store.canStart else { return }
        preparing = true
        defer { preparing = false }
        await purchase.prepareForGeneration()
        guard visible, phase == .active, choosingTheme, store.level == level, store.canStart else { return }
        guard purchase.hasGenerationAllowance else {
            attemptedExhaustedTheme = true
            return
        }
        guard let reservation = purchase.reserveGeneration() else { return }
        request = reservation
        notice = nil
        let writer = LearningReadingGeneration(catalog: catalog)
        let words = store.dueWords(for: level, limit: level.newWordQuota).map(\.lemma)
        let excludedTitles = Set(store.stories.filter {
            store.hiddenStoryIDs.contains($0.id)
        }.map { $0.title.lowercased() })

        generation = Task {
            let generated = await writer.generate(level: level, theme: theme, expectedWords: words,
                                                  excludedTitles: excludedTitles)
            guard !Task.isCancelled, request == reservation else { return }
            let result = generated ?? fallback(writer: writer, level: level, theme: theme)
            deliver(result, for: reservation)
        }
        deadline = Task {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard request == reservation else { return }
            deliver(fallback(writer: writer, level: level, theme: theme), for: reservation)
        }
    }

    private func fallback(writer: LearningReadingGeneration, level: LearningLevel, theme: LearningTheme) -> LearningStory? {
        writer.fallback(level: level, theme: theme, stories: store.stories,
                        sessions: store.sessions, hiddenIDs: store.hiddenStoryIDs)
    }

    private func deliver(_ result: LearningStory?, for reservation: LearningPurchases.GenerationReservation) {
        guard request == reservation else { return }
        let saved = result.map { store.save($0) } ?? false
        purchase.finishGeneration(reservation, deliveredGeneratedStory: saved && result?.source == .model)
        generation?.cancel()
        deadline?.cancel()
        generation = nil
        deadline = nil
        request = nil
        if saved, let result {
            choosingTheme = false
            story = result
        } else {
            notice = store.message ?? "还没有适合这个级别的新故事。可以回到首页重读。"
        }
    }

    private func cancelGeneration() {
        guard let request else { return }
        purchase.finishGeneration(request, deliveredGeneratedStory: false)
        generation?.cancel()
        deadline?.cancel()
        generation = nil
        deadline = nil
        self.request = nil
    }
}

private struct LearningReader: View {
    @ObservedObject var store: LearningStore
    let story: LearningStory
    let catalog: LearningCatalog
    let onFinish: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var phase
    @StateObject private var speaker = LearningReadingSpeaker()
    @ScaledMetric(relativeTo: .title2) private var textSize = 26.0
    @State private var page = 0
    @State private var initialized = false
    @State private var completed = false
    @State private var word: ReadingWord?
    @State private var activityPresented = false
    @State private var started: ContinuousClock.Instant?
    @State private var lastPageStarted: ContinuousClock.Instant?
    @State private var quizItems: [LearningQuizItem]?
    @State private var illustration: UIImage?
    private let pages: [[String]]
    private let sentences: [String]
    private var pageOffset: Int { pages.prefix(page).reduce(0) { $0 + $1.count } }
    private var theme: LearningTheme? { catalog.themes.first { $0.key == story.theme } }

    init(store: LearningStore, story: LearningStory, catalog: LearningCatalog, onFinish: @escaping () -> Void) {
        self.store = store
        self.story = story
        self.catalog = catalog
        self.onFinish = onFinish
        let pages = LearningReadingText.pages(in: story.paragraphs)
        self.pages = pages
        sentences = pages.flatMap { $0 }
    }

    var body: some View {
        Group {
            if pages.indices.contains(page) {
                readingPage
            } else {
                ContentUnavailableView("这篇故事暂时无法打开", systemImage: "book.closed")
            }
        }
        .navigationTitle(story.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: initialize)
        .onDisappear {
            checkpoint()
            speaker.stop()
        }
        .onChange(of: phase) { _, next in
            if next != .active {
                checkpoint()
                lastPageStarted = nil
                speaker.stop()
            }
        }
        .onChange(of: speaker.currentSentence) { _, index in
            guard let index,
                  let target = pages.indices.first(where: { pageIndex in
                      let start = pages.prefix(pageIndex).reduce(0) { $0 + $1.count }
                      return (start..<start + pages[pageIndex].count).contains(index)
                  }) else { return }
            if target != page { turn(to: target, narrated: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { _ in
            speaker.stop()
        }
        .task(id: timerKey) { await trackReading() }
        .task(id: story.id) {
            guard story.source == .model else { return }
            quizItems = await LearningQuizBuilder.generated(for: story, catalog: catalog)
        }
        .task(id: story.id) { await loadIllustration() }
        .sheet(item: $word, onDismiss: { speaker.stop() }) { selected in
            LearningWordCard(word: selected, rate: store.ttsRate)
                .presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $activityPresented) {
            LearningReadingActivities(
                store: store,
                story: story,
                catalog: catalog,
                sentences: sentences,
                quizItems: quizItems,
                onFinish: {
                    activityPresented = false
                    onFinish()
                }
            )
        }
    }

    private var readingPage: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Color.clear.frame(height: 0).id("page-start").accessibilityHidden(true)
                    if page == 0 { cover }
                    if let message = store.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                    Text("第 \(page + 1) 页 / 共 \(pages.count) 页")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityValue(story.level.label)
                    ForEach(Array(pages[page].enumerated()), id: \.offset) { offset, sentence in
                        sentenceRow(sentence, index: pageOffset + offset)
                    }
                }
                .frame(maxWidth: 580)
                .padding()
                .frame(maxWidth: .infinity)
            }
            .onChange(of: page) { _, _ in proxy.scrollTo("page-start", anchor: .top) }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                let controls = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                controls {
                    Button { turn(to: page - 1) } label: {
                        Image(systemName: "arrow.left")
                    }
                    .accessibilityLabel("上一页")
                    .disabled(page == 0)
                    if speaker.isPlaying {
                        Button(speaker.isPaused ? "继续" : "暂停",
                               systemImage: speaker.isPaused ? "play.fill" : "pause.fill") {
                            speaker.togglePause()
                        }
                        Button("停止", systemImage: "stop.fill") { speaker.stop() }
                            .labelStyle(.iconOnly)
                    } else {
                        Button("朗读故事", systemImage: "play.fill") {
                            speaker.speak(Array(sentences.enumerated()).dropFirst(pageOffset).map {
                                (text: $0.element, index: $0.offset)
                            }, rate: store.ttsRate)
                        }
                    }
                    Button { turn(to: page + 1) } label: {
                        Image(systemName: "arrow.right")
                    }
                    .accessibilityLabel("下一页")
                    .disabled(page == pages.count - 1)
                }
                if completed && page == pages.count - 1 {
                    Button("读完啦", systemImage: "star.fill") {
                        checkpoint()
                        speaker.stop()
                        activityPresented = true
                    }
                    .buttonStyle(SproutButtonStyle(color: .mint))
                }
            }
            .frame(maxWidth: .infinity)
            .buttonStyle(SproutButtonStyle(color: .sky))
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(.regularMaterial)
        }
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "learning-word", let key = url.host,
                  let spelling = url.pathComponents.last else { return .discarded }
            openWord(spelling, key: key)
            return .handled
        })
    }

    private var cover: some View {
        Group {
            if let illustration {
                Image(uiImage: illustration)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 240)
                    .clipShape(.rect(cornerRadius: 20))
            } else {
                let colors: [Color] = [.mint, .teal, .blue, .indigo, .purple, .orange]
                let color = colors[story.level.rawValue - 1]
                ZStack {
                    LinearGradient(colors: [color.opacity(0.15), color.opacity(0.36)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Circle().fill(Color.white.opacity(0.65)).frame(width: 106, height: 106)
                    Image(systemName: theme?.symbol ?? "book.fill")
                        .font(.system(size: 48, weight: .semibold))
                        .foregroundStyle(color)
                }
                .frame(height: 170)
                .clipShape(.rect(cornerRadius: 20))
            }
        }
        .accessibilityHidden(true)
    }

    private func sentenceRow(_ sentence: String, index: Int) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(attributed(sentence))
                .underline(speaker.currentSentence == index, pattern: .solid, color: .teal)
                .font(.system(size: textSize, design: .serif))
                .textSelection(.disabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.locale, Locale(identifier: "en-US"))
            Button {
                speaker.speak([(text: sentence, index: index)], rate: store.ttsRate)
            } label: {
                Image(systemName: "speaker.wave.2")
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("朗读本句")
        }
        .padding(8)
        .background(speaker.currentSentence == index ? Color.teal.opacity(0.18) : .clear,
                    in: RoundedRectangle(cornerRadius: 12))
    }

    private func attributed(_ sentence: String) -> AttributedString {
        var text = AttributedString()
        var cursor = sentence.startIndex
        for range in LearningReadingText.wordRanges(in: sentence) {
            text += AttributedString(String(sentence[cursor..<range.lowerBound]))
            let spelling = String(sentence[range])
            let canonical = LearningReadingText.canonical(spelling)
            let lemma = catalog.word(for: canonical)?.lemma ?? canonical
            var part = AttributedString(spelling)
            var components = URLComponents()
            components.scheme = "learning-word"
            components.host = canonical
            components.path = "/" + spelling
            part.link = components.url
            part.foregroundColor = .primary
            if story.newWords.contains(lemma) {
                part.foregroundColor = .teal
                part.underlineStyle = Text.LineStyle(pattern: .dot, color: .teal)
            } else {
                part.underlineStyle = Text.LineStyle(pattern: .solid, color: .clear)
            }
            text += part
            cursor = range.upperBound
        }
        text += AttributedString(String(sentence[cursor...]))
        return text
    }

    private func openWord(_ spelling: String, key: String) {
        checkpoint()
        lastPageStarted = nil
        speaker.stop()
        let entry = catalog.word(for: key)
        let lemma = entry?.lemma ?? key
        word = ReadingWord(spelling: spelling, entry: entry, isNew: story.newWords.contains(lemma))
    }

    private func initialize() {
        guard !initialized else { return }
        initialized = true
        let saved = store.sessions.first { $0.storyID == story.id }
        completed = saved?.completedAt != nil
        if !completed { page = min(max(saved?.page ?? 0, 0), max(0, pages.count - 1)) }
        if saved == nil, !pages.isEmpty { store.progress(storyID: story.id, page: page, elapsed: 0) }
    }

    private func turn(to newPage: Int, narrated: Bool = false) {
        guard pages.indices.contains(newPage), newPage != page else { return }
        checkpoint()
        if !narrated { speaker.stop() }
        lastPageStarted = nil
        page = newPage
        store.progress(storyID: story.id, page: page, elapsed: 0)
    }

    private var timerKey: String {
        "\(page)|\(initialized && phase == .active && word == nil && !activityPresented)"
    }

    private func trackReading() async {
        guard initialized, phase == .active, pages.indices.contains(page),
              word == nil, !activityPresented else { return }
        let observedPage = page
        started = .now
        lastPageStarted = page == pages.count - 1 ? .now : nil
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard page == observedPage, phase == .active,
                  word == nil, !activityPresented, !Task.isCancelled else { return }
            let now = ContinuousClock.now
            if !completed, let lastPageStarted, lastPageStarted.duration(to: now) >= .seconds(3) {
                checkpoint()
                started = .now
            } else if let started, started.duration(to: now) >= .seconds(5) {
                checkpoint()
                self.started = .now
            }
        }
    }

    private func checkpoint() {
        guard let started else { return }
        self.started = nil
        let now = ContinuousClock.now
        let interval = started.duration(to: now).components
        let elapsed = Double(interval.seconds) + Double(interval.attoseconds) / 1e18
        let finishing = !completed && (lastPageStarted?.duration(to: now) ?? .zero) >= .seconds(3)
        if finishing { completed = true }
        store.progress(storyID: story.id, page: page, elapsed: elapsed, completed: finishing)
    }

    private func loadIllustration() async {
        if let cached = LearningReadingArtwork.cached(for: story) {
            illustration = cached
            return
        }
        guard let theme, story.source == .model else { return }
        let started = ContinuousClock.now
        let job = Task { await LearningReadingArtwork.generate(for: story, theme: theme) }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            job.cancel()
        }
        defer { timeout.cancel() }
        let image = await withTaskCancellationHandler {
            await job.value
        } onCancel: {
            job.cancel()
        }
        if !Task.isCancelled, started.duration(to: .now) <= .seconds(8) { illustration = image }
    }
}

private struct ReadingWord: Identifiable {
    let spelling: String
    let entry: LearningWord?
    let isNew: Bool
    var id: String { spelling }
}

private struct LearningWordCard: View {
    let word: ReadingWord
    let rate: Float
    @StateObject private var speaker = LearningReadingSpeaker()
    @State private var generated: String?
    @State private var lookingUp = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(word.spelling).font(.largeTitle.weight(.semibold))
                    if word.isNew {
                        Text("新词").font(.caption.weight(.semibold))
                            .padding(6).background(.teal.opacity(0.14), in: Capsule())
                    }
                }
                if let entry = word.entry {
                    Text(entry.phonetic).foregroundStyle(.secondary)
                    Text(entry.zh).font(.title2)
                } else if let generated {
                    Text(generated).font(.title2)
                } else if lookingUp {
                    ProgressView("在找词义…")
                }
                Button("听发音", systemImage: "speaker.wave.2.fill") {
                    speaker.speak([(text: word.spelling, index: nil)], rate: rate)
                }
                .buttonStyle(SproutButtonStyle(color: .mint))
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .task(id: phase) {
            guard phase == .active, word.entry == nil, generated == nil else { return }
            lookingUp = true
            defer { lookingUp = false }
            generated = await LearningReadingDefinition.lookup(LearningReadingText.canonical(word.spelling))
        }
        .onDisappear { speaker.stop() }
        .onChange(of: phase) { _, next in if next != .active { speaker.stop() } }
    }
}

@MainActor
enum LearningReadingDefinition {
    private static let preferenceKey = "learning.generatedDefinitions"

    static func clear() { UserDefaults.standard.removeObject(forKey: preferenceKey) }

    fileprivate static func lookup(_ word: String) async -> String? {
        guard word.range(of: #"^[a-z]{2,24}$"#, options: .regularExpression) != nil,
              !LearningCatalog.shared.properNouns.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) else {
            return nil
        }
        var saved = UserDefaults.standard.dictionary(forKey: preferenceKey) as? [String: String] ?? [:]
        if let cached = saved[word] { return cached }

        // TODO(real-device): Verify the short local lookup and pronunciation-only fallback.
        let model = SystemLanguageModel.default
        guard model.isAvailable, model.supportsLocale(Locale(identifier: "zh-Hans")) else { return nil }
        let session = LanguageModelSession(model: model, instructions: """
        Provide a short Simplified Chinese dictionary gloss for a safe English word for a young
        child. Reply with only the usual meaning in up to twelve Chinese characters, with nothing
        else. Leave the gloss empty for a name, an unsafe word or a word you do not recognize.
        """)
        guard let attempt = try? await session.respond(to: word, generating: LearningDefinitionDraft.self),
              !Task.isCancelled else { return nil }
        let meaning = attempt.content.meaning
        guard meaning.range(of: #"^[\p{Han}]{1,12}$"#, options: .regularExpression) != nil,
              !["暴力", "色情", "杀", "枪", "自残", "毒", "性", "仇", "血", "死"].contains(where: meaning.contains) else {
            return nil
        }
        saved = UserDefaults.standard.dictionary(forKey: preferenceKey) as? [String: String] ?? [:]
        if saved.count < 256 {
            saved[word] = meaning
            UserDefaults.standard.set(saved, forKey: preferenceKey)
        }
        return meaning
    }
}

@Generable
private struct LearningDefinitionDraft {
    var meaning: String
}

private struct LearningReadingActivities: View {
    @ObservedObject var store: LearningStore
    let story: LearningStory
    let catalog: LearningCatalog
    let sentences: [String]
    let quizItems: [LearningQuizItem]?
    let onFinish: () -> Void

    private enum Step { case intro, repeatStory, quiz, done }

    @State private var step = Step.intro
    @StateObject private var speaker = LearningReadingSpeaker()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .intro:
                    VStack(spacing: 18) {
                        Image(systemName: "star.circle.fill").font(.system(size: 54)).foregroundStyle(.yellow)
                            .accessibilityHidden(true)
                        Text("你读完了！").font(.largeTitle.weight(.semibold))
                        Button("开始跟读", systemImage: "waveform") { step = .repeatStory }
                            .buttonStyle(SproutButtonStyle(color: .mint))
                        Button("直接答题") { step = .quiz }
                            .buttonStyle(SproutButtonStyle(color: .sky))
                    }
                    .padding()
                case .repeatStory:
                    LearningPracticeView(sentences: sentences, contractions: catalog.contractions, rate: store.ttsRate) { finished in
                        if finished { store.completeActivity(id: "follow-along:" + story.id) }
                        step = .quiz
                    }
                case .quiz:
                    LearningQuizView(story: story, catalog: catalog, preparedItems: quizItems) { answer in
                        store.reportQuiz(storyID: story.id, lemma: answer.targetWord, correct: answer.correct)
                    } onComplete: {
                        step = .done
                    }
                case .done:
                    completion
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private var completion: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "star.fill")
                    .font(.system(size: 52)).foregroundStyle(.yellow).accessibilityHidden(true)
                Text("太棒啦！").font(.largeTitle.bold())
                if !story.newWords.isEmpty {
                    Text("回顾本篇新词").font(.headline)
                    ScrollView(.horizontal) {
                        HStack(spacing: 12) {
                            ForEach(story.newWords, id: \.self) { word in
                                Button {
                                    speaker.speak([(text: word, index: nil)], rate: store.ttsRate)
                                } label: {
                                    VStack(spacing: 8) {
                                        Label(word, systemImage: "speaker.wave.2").font(.title3.bold())
                                        if let definition = catalog.word(for: word)?.zh {
                                            Text(definition).font(.subheadline).foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding()
                                }
                                .buttonStyle(SproutButtonStyle(color: .sky))
                            }
                        }
                    }
                }
                Button("回首页", action: onFinish).buttonStyle(SproutButtonStyle(color: .mint))
            }
            .padding()
            .frame(maxWidth: .infinity)
        }
        .onDisappear { speaker.stop() }
    }
}

@MainActor
private final class LearningReadingSpeaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var currentSentence: Int?
    @Published private(set) var isPlaying = false
    @Published private(set) var isPaused = false

    private struct Cue {
        let index: Int?
    }

    private let synthesizer = AVSpeechSynthesizer()
    private var pending: [ObjectIdentifier: Cue] = [:]

    override init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = false
    }

    func speak(_ lines: [(text: String, index: Int?)], rate: Float) {
        stop()
        guard !lines.isEmpty,
              let voice = AVSpeechSynthesisVoice.speechVoices().first(where: {
                  $0.language == "en-US" && !$0.voiceTraits.contains(.isPersonalVoice)
              }) ?? AVSpeechSynthesisVoice(language: "en-US"),
              !voice.voiceTraits.contains(.isPersonalVoice) else { return }
        let utterances = lines.map { line in
            let utterance = AVSpeechUtterance(string: line.text)
            utterance.voice = voice
            utterance.rate = rate
            pending[ObjectIdentifier(utterance)] = Cue(index: line.index)
            return utterance
        }
        isPlaying = true
        utterances.forEach { synthesizer.speak($0) }
    }

    func togglePause() {
        guard isPlaying else { return }
        if isPaused {
            if synthesizer.continueSpeaking() { isPaused = false }
        } else if synthesizer.pauseSpeaking(at: .immediate) {
            isPaused = true
        }
    }

    func stop() {
        pending.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        currentSentence = nil
        isPlaying = false
        isPaused = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let cue = pending[key] else { return }
            currentSentence = cue.index
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finished(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finished(ObjectIdentifier(utterance))
    }

    nonisolated private func finished(_ key: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, pending.removeValue(forKey: key) != nil, pending.isEmpty else { return }
            currentSentence = nil
            isPlaying = false
            isPaused = false
        }
    }
}
