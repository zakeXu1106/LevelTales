import AVFoundation
import SwiftUI

struct FamilyHome: View {
    let modelAvailable: Bool
    var productScope = ProductScope.current
    @StateObject private var store = LibraryStore(storageURL: ProductScope.current.previewLibraryURL)
    @StateObject private var learning = LearningStore(inMemory: ProductScope.current.localPreview)
    @StateObject private var purchase = LearningPurchases()
    @StateObject private var parentSession = ParentSession()
    @Environment(\.scenePhase) private var phase
    @State private var loadedProfile: UUID?
    @State private var hasProfileError = false
    @State private var pendingDeletion = false
    @State private var deletionRetryFailed = false
    @AppStorage(AccountDeletionLocalCleanup.key) private var pendingLocalDeletion = false
    @AppStorage(AccountDeletionLocalCleanup.requestKey) private var pendingRemoteDeletion = ""
    @State private var navigationRevision = UUID()
    @State private var parentRetry = false
    @State private var adventure: AdventureProgress?
    @State private var portraitRevision = UUID()
    private let adventures = AdventureProgressRepository(preferences: .standard)

    var body: some View {
        NavigationStack {
            Group {
                if !productScope.localPreview && (pendingDeletion || pendingLocalDeletion || !pendingRemoteDeletion.isEmpty) {
                    VStack(spacing: 14) {
                        Text(pendingLocalDeletion ? "继续清除本机档案" : "正在确认账号删除结果")
                        if deletionRetryFailed { Text("暂时无法完成，请重试。") }
                        if pendingDeletion { ProgressView() }
                        Button("重试") { Task { await checkAccountDeletionThenLoadProfile() } }
                            .disabled(pendingDeletion)
                    }
                } else if !productScope.learningEnabled, store.family != nil {
                    readAlongHome
                } else if hasProfileError {
                    ContentUnavailableView("暂时无法打开学习进度", systemImage: "exclamationmark.circle",
                                           description: Text("原档案仍保存在本机。请重新打开 App 后重试。"))
                } else if store.family == nil {
                    ContentUnavailableView("暂时无法打开学习档案", systemImage: "person.crop.circle.badge.exclamationmark",
                                           description: Text(store.message ?? "请重新打开 App 后重试。"))
                } else if loadedProfile != store.family?.profileID {
                    ProgressView("加载学习进度")
                } else if let adventure {
                    home(adventure)
                } else {
                    AdventureOnboardingView(library: store, onFinish: saveAdventure)
                }
            }
        }
        .tint(productScope.learningEnabled ? nil : SproutTheme.day.accent)
        .preferredColorScheme(productScope.learningEnabled ? nil : .light)
        .id(navigationRevision)
        .environmentObject(parentSession)
        .onChange(of: parentSession.verificationDeferred) {
            navigationRevision = UUID()
            parentRetry = true
        }
        .alert("稍后再试", isPresented: $parentRetry) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("已回到首页。请稍等 30 秒再请家长验证。")
        }
        .task(id: store.family?.profileID) {
            await checkAccountDeletionThenLoadProfile()
        }
        .task(id: phase) {
            if phase == .active && !productScope.localPreview { await FamilyVoiceClient.shared.validateCatalogAppleCredential() }
        }
        .onChange(of: phase) { _, phase in
            parentSession.sceneChanged(phase)
            if phase == .active && (pendingLocalDeletion || !pendingRemoteDeletion.isEmpty) {
                Task { await checkAccountDeletionThenLoadProfile() }
            }
        }
    }

    private var profile: UUID? { store.family?.profileID }
    private let forest = Color(red: 0.10, green: 0.27, blue: 0.21)

    private var readAlongHome: some View {
        ReadAlongHome(store: store, avatar: adventure?.avatar ?? AdventureAvatar()) {
            readAlongParentSpace
        }
    }

    private var readAlongParentSpace: some View {
        List {
            Section("家庭创作") {
                NavigationLink("声音管理") { FamilyVoiceView() }
                NavigationLink("管理绘本") { LibraryView(store: store) }
                NavigationLink(productScope.localPreview ? "绘本创作体验" : "AI 创作与记录") { ReadAlongStudioView(store: store) }
            }
            Section("亲子伴读") {
                NavigationLink("陪伴记录") { ReadAlongListeningHistory(store: store) }
                NavigationLink("收听设置") { ReadAlongListeningSettings() }
                NavigationLink("今晚的书") { ReadAlongTonightEditor(store: store) }
                NavigationLink("宝宝档案（选填）") { ProfileView(store: store) }
            }
            if productScope.localPreview {
                Label("免登录体验 · 独立本机书架", systemImage: "iphone")
                Text("创作和声音使用本机示例。此处不会连接真实家庭账号。").font(.footnote)
            } else {
                NavigationLink("家庭账号") { FamilySignInView(onAccountDeleted: clearDeletedAccount) }
            }
            NavigationLink("购买与恢复") { ReadAlongPurchaseView(purchase: purchase) }
            if let profile {
                let preferences = ReadAlongLocalPreferences(profile: profile)
                NavigationLink("亲子共读记录") { ReadAlongCoReadingHistory(preferences: preferences) }
                LabeledContent("已收集故事星", value: String(preferences.activity.starCount))
                NavigationLink("我的晚安录音与共读声音") { FamilyClosingSettings(preferences: preferences) }
                let month = preferences.activity.monthSummary()
                Section("本月陪伴") {
                    Text("听完故事 \(month.days) 天 · 共 \(month.books) 本 · 跨日重听 \(month.repeats) 次")
                    Text("按本机听完的日期统计，同一天同一本只记一次。").font(.caption)
                }
            }
        }
        .storyFormStyle()
        .navigationTitle("家长空间")
    }

    private func home(_ progress: AdventureProgress) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 26) {
                header(progress)
                routeCard(progress)
                exploreLearning
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("小芽英语")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ParentAccessLink("家长空间", systemImage: "person.2") { parentSpace(progress) }
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    private func header(_ progress: AdventureProgress) -> some View {
        let nickname = store.family?.nickname ?? ""
        return HStack(spacing: 12) {
            Text(nickname.isEmpty ? "你好，小探险家" : "你好，\(nickname)")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            NavigationLink {
                characterSpace(progress, parent: false)
            } label: {
                AdventurePortraitBadge(profile: profile, avatar: progress.avatar, size: 52,
                                       apron: progress.hasFinished(.breakfast))
                    .id(portraitRevision)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("我的角色")
        }
    }

    private func routeCard(_ progress: AdventureProgress) -> some View {
        let chapter = progress.next?.chapter ?? .rain
        let chapterNumber = (AdventureChapter.allCases.firstIndex(of: chapter) ?? 0) + 1
        let chapterCompleted = chapter.levels.filter { progress.isComplete($0) }.count
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(progress.next == nil ? "闯关路线已完成" : "继续学习 · 第 \(chapterNumber) 章")
                        .foregroundStyle(forest.opacity(0.82))
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    Text(progress.next?.title ?? "三章全部完成")
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    if progress.next != nil {
                        Text(chapter.title).font(.footnote).foregroundStyle(forest.opacity(0.82))
                    }
                }
                Spacer(minLength: 0)
                AdventurePortraitBadge(profile: profile, avatar: progress.avatar, size: 86,
                                       apron: progress.hasFinished(.breakfast))
                    .id(portraitRevision)
            }
            HStack(spacing: 6) {
                ForEach(chapter.levels) { level in
                    Capsule()
                        .fill(progress.isComplete(level) ? forest : forest.opacity(0.15))
                        .frame(height: 7)
                }
            }
            .accessibilityLabel("本章已完成 \(chapterCompleted) 关，共 \(chapter.levels.count) 关")
            if let next = progress.next {
                NavigationLink {
                    BreakfastChallengeView(level: next, avatar: progress.avatar,
                                           ageBand: store.learningAgeBand, profile: profile,
                                           plan: progress.plan(for: next, readingLevel: learning.level?.rawValue),
                                           record: recordAnswer, finish: finishLevel)
                } label: {
                    Label("继续闯关", systemImage: "arrow.right.circle.fill")
                        .font(.system(.headline, design: .rounded, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .foregroundStyle(.white)
                        .background(forest, in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            }
            NavigationLink {
                BreakfastMapView(progress: Binding(get: { adventure ?? progress }, set: { _ in }),
                                 ageBand: store.learningAgeBand, profile: profile,
                                 readingLevel: learning.level?.rawValue, record: recordAnswer, finish: finishLevel)
                    .id(portraitRevision)
            } label: {
                Label("查看路线地图", systemImage: "map")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .foregroundStyle(forest)
        .background(Color(red: 0.89, green: 0.95, blue: 0.88), in: RoundedRectangle(cornerRadius: 26))
    }

    private var exploreLearning: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("今天想学什么？")
                .font(.system(.title3, design: .rounded, weight: .bold))
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                studyLink("读绘本", detail: "一起读故事，也可以听旁白", icon: "books.vertical.fill", color: .mint) {
                    LibraryView(store: store)
                }
                Divider().padding(.leading, 58)
                studyLink("练英语阅读", detail: "按英语级别读故事、跟读和答题", icon: "character.book.closed.fill", color: .sky) {
                    LearningReadingHome(store: learning, purchase: purchase)
                }
                Divider().padding(.leading, 58)
                studyLink("做亲子活动", detail: "按年龄找生活场景和互动练习", icon: "hands.sparkles.fill", color: .peach) {
                    LearningCurriculumView(library: store, store: learning)
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))

            studyLink("查看今日计划", detail: "安排课程、活动和绘本共读", icon: "calendar", color: .lilac) {
                DailyLearningView(library: store, store: learning)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func studyLink<Destination: View>(_ title: String, detail: String, icon: String, color: SproutColor,
                                              @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination()) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 35, height: 35)
                    .foregroundStyle(color.ink)
                    .background(color.surface, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 60)
            .contentShape(Rectangle())
            .foregroundStyle(Color.primary)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
    }

    private func characterSpace(_ progress: AdventureProgress, parent: Bool) -> some View {
        List {
            Section {
                AdventurePortraitBadge(profile: profile, avatar: progress.avatar, size: 96,
                                       apron: progress.hasFinished(.breakfast))
                    .id(portraitRevision)
                    .frame(maxWidth: .infinity)
                NavigationLink("编辑默认 Q 版角色") {
                    AdventureAvatarView(avatar: progress.avatar, save: changeAvatar)
                }
                if let profile {
                    if parent {
                        NavigationLink("照片形象") { AdventurePortraitSettings(profile: profile, onChange: refreshPortrait) }
                    } else {
                        ParentAccessLink("家长设置照片形象", systemImage: "photo") {
                            AdventurePortraitSettings(profile: profile, onChange: refreshPortrait)
                        }
                    }
                }
            }
        }
        .navigationTitle("我的角色")
    }

    private func parentSpace(_ progress: AdventureProgress) -> some View {
        List {
            Section("学习") {
                NavigationLink("闯关与复习报告") {
                    AdventureLearningReport(progress: adventure ?? progress, level: learning.level?.rawValue, ageBand: store.learningAgeBand)
                }
                NavigationLink("英语定级") { LearningPlacementView(store: learning) }
                NavigationLink("英语学习报告") { LearningReportView(store: learning) }
                NavigationLink("成长趋势") { LearningGrowthView(learning: learning, library: store) }
                NavigationLink("共读记录") { GrowthView(store: store) }
            }
            Section("创作与声音") {
                NavigationLink("创作家庭绘本") {
                    if modelAvailable { StoryStudioView(store: store, learning: learning) }
                    else { UnsupportedDeviceView(forStoryCreation: true) }
                }
                NavigationLink("家庭声音") { FamilyVoiceView() }
            }
            Section("我的家庭") {
                NavigationLink("宝宝档案") { ProfileView(store: store) }
                NavigationLink("主人公形象") { characterSpace(adventure ?? progress, parent: true) }
                NavigationLink("家庭账号") { FamilySignInView(onAccountDeleted: clearDeletedAccount) }
                NavigationLink("购买与恢复") { LearningPurchaseView(purchase: purchase) }
            }
        }
        .navigationTitle("家长空间")
    }

    private func clearDeletedAccount() throws {
        guard let profile else { throw LocalCleanupError.unavailable }
        try StoryDraftStorage(profileID: profile).removeAll()
        try StoryIllustrationStore.removeAll(for: profile)
        try ReadAlongDeviceAudio.removeAll(profile: profile)
        ReadAlongListeningBudget(preferences: .standard).clear()
        let local = ReadAlongLocalPreferences(profile: profile)
        if FileManager.default.fileExists(atPath: local.goodnightFile.path) {
            try FileManager.default.removeItem(at: local.goodnightFile)
        }
        local.clear()
        try AdventurePortraitDisk.delete(for: profile)
        guard learning.clearLearning() else { throw LocalCleanupError.unavailable }
        LearningReadingDefinition.clear()
        adventures.remove(profile: profile)
        for key in UserDefaults.standard.dictionaryRepresentation().keys
            where key.hasPrefix(NarratorSettings.key(owner: "")) || key.hasPrefix("xiaoya.family.edition|") || key.hasPrefix("xiaoya.family.book|") {
            UserDefaults.standard.removeObject(forKey: key)
        }
        try store.resetFamilyData()
        adventure = nil
        parentSession.lock()
        navigationRevision = UUID()
        refreshPortrait()
    }

    private func checkAccountDeletionThenLoadProfile() async {
        guard !productScope.localPreview, !pendingDeletion, !AccountDeletionLocalCleanup.requestInFlight else { return }
        if AccountDeletionLocalCleanup.isPending || AccountDeletionLocalCleanup.hasUnconfirmedRequest {
            pendingDeletion = true
            deletionRetryFailed = false
            defer { pendingDeletion = false }
            do {
                if !AccountDeletionLocalCleanup.isPending { _ = try await AccountDeletionLocalCleanup.recoverReceipt() }
                if AccountDeletionLocalCleanup.isPending {
                    FamilyVoiceClient.shared.signOut()
                    try AccountDeletionLocalCleanup.finish(clearDeletedAccount)
                }
            } catch is CancellationError {
                return
            } catch {
                deletionRetryFailed = true
                return
            }
        }
        let profile = store.family?.profileID
        do {
            adventure = try profile.flatMap { try adventures.loadForUpgrade(profile: $0) }
            hasProfileError = false
        } catch {
            adventure = nil
            hasProfileError = true
        }
        loadedProfile = profile
    }

    private enum LocalCleanupError: Error {
        case unavailable
    }

    private func refreshPortrait() { portraitRevision = UUID() }

    private func recordAnswer(_ question: AdventureQuestion, correct: Bool) -> Bool {
        guard var progress = adventure else { return false }
        progress.recordAttempt(question: question, correct: correct)
        return saveAdventure(progress)
    }

    private func saveAdventure(_ progress: AdventureProgress) -> Bool {
        guard let profile = store.family?.profileID, profile == loadedProfile else { return false }
        do {
            try adventures.save(progress, profile: profile)
            adventure = progress
            return true
        } catch {
            return false
        }
    }

    private func changeAvatar(_ avatar: AdventureAvatar) -> Bool {
        guard var progress = adventure else { return false }
        progress.avatar = avatar
        return saveAdventure(progress)
    }

    private func finishLevel(_ level: BreakfastLevel, duration: Double) -> Bool {
        guard var progress = adventure else { return false }
        if progress.isComplete(level) { return true }
        guard progress.complete(level, duration: duration) else { return false }
        if let template = LibraryTemplate.adventureStory(for: level) {
            let version = template.versionID
            let alreadyRecorded = store.visits.contains {
                $0.versionID == version && $0.profileID == store.family?.profileID && $0.finishedAt != nil
            }
            if !alreadyRecorded {
                guard let book = store.books.first(where: { $0.versionID == version }),
                      let visit = store.open(book) else { return false }
                store.checkpoint(visit, page: book.pages.count - 1, position: 0, elapsed: duration, finish: true)
                guard visit.finishedAt != nil, store.message == nil else { return false }
            }
        }
        return saveAdventure(progress)
    }
}

struct FamilyClosingSettings: View {
    let preferences: ReadAlongLocalPreferences
    var storyID: String? = nil
    @State private var opening = true
    private var fileURL: URL {
        guard let storyID else { return preferences.goodnightFile }
        return preferences.greeting(storyID, opening: opening)
    }
    @EnvironmentObject private var parent: ParentSession
    @Environment(\.scenePhase) private var phase
    @State private var choice = "off"
    @State private var breeze = false
    @State private var consent = false
    @State private var schedule = "all"
    @State private var hasClip = false
    @State private var message = ""
    @State private var recorder: AVAudioRecorder?
    @State private var listen: AVAudioPlayer?
    @State private var draft: Data?
    @State private var capture: Task<Void, Never>?

    var body: some View {
        Form {
            if storyID != nil {
                Section("只在这本专属绘本中播放") {
                    Picker("留言位置", selection: $opening) {
                        Text("开场").tag(true)
                        Text("晚安").tag(false)
                    }.pickerStyle(.segmented).disabled(capture != nil || draft != nil)
                    Text(opening ? "从第一页连续播放时，先听你的声音。" : "整本自然播完时播放，优先于通用晚安留言。")
                }
            } else {
            Section("睡前播完最后一本") {
                Picker("晚安方式", selection: $choice) {
                    Text("安静结束").tag("off")
                    if hasClip { Text("我的原声").tag("local") }
                    if !ProductScope.current.localPreview { Text("已授权的家人旁白").tag("family") }
                }
                Text("只在自然播完时说晚安。定时结束、打断或所选声音不可用时保持安静。").font(.footnote)
            }
            if choice == "local" && hasClip {
                Section("这句晚安什么时候播放？") {
                    Picker("播放范围", selection: $schedule) {
                        Text("每晚").tag("all")
                        Text("仅今晚 · 到早上六点").tag("tonight")
                        ForEach(CottageSample.collection) { original in
                            Text("仅专属版 · " + original.topic).tag(original.personalID)
                        }
                    }
                    Text("家庭故事请打开护眼夜读，其他绘本请用睡前模式。整本自然播完才会播放。")
                        .font(.footnote)
                }
            }
            }
            Section("录制留言 · 5 至 30 秒") {
                Toggle("我同意录下自己的声音，仅存本机，随时可删", isOn: $consent)
                    .disabled(capture != nil)
                if recorder != nil {
                    Button("停止录制") { finish() }
                } else {
                    Button("开始录音") { start() }.disabled(!consent || capture != nil)
                }
                if draft != nil || hasClip {
                    Button(draft == nil ? "试听原声" : "试听新录音") { play() }
                    Button("停止试听") { listen?.stop() }
                    if let draft {
                        Button("保存并启用（替换旧录音）") { save(draft) }
                        Button("丢弃新录音") { listen?.stop(); self.draft = nil }
                    } else {
                        Button("删除这条留言", role: .destructive) { removeClip() }
                    }
                }
                if !message.isEmpty { Text(message).font(.footnote) }
            }.disabled(!parent.isOpen)
            if storyID == nil {
            Section("看图共读") {
                Toggle("播放轻风环境声", isOn: $breeze)
                Text("仅跟随共读旁白播放，睡前模式自动关闭。").font(.caption)
            }
        }
        }
        .navigationTitle(storyID == nil ? "家的声音" : "给这本书留言")
        .onChange(of: opening) {
            listen?.stop()
            hasClip = FileManager.default.fileExists(atPath: fileURL.path)
            message = ""
        }
        .onAppear {
            hasClip = FileManager.default.fileExists(atPath: fileURL.path)
            guard storyID == nil else { return }
            let scope = preferences.closingScope
            schedule = (scope == "all" || CottageSample.collection.contains { $0.personalID == scope }) ? scope : "tonight"
            choice = preferences.closingVoice
            if choice == "local" && (!hasClip || (schedule == "tonight" && !preferences.permitsLocalEnding(for: nil))) {
                choice = "off"
            }
            breeze = preferences.ambience
        }
        .onChange(of: choice) {
            preferences.closingVoice = choice
            if choice == "local" { applySchedule() }
        }
        .onChange(of: schedule) {
            if choice == "local" { applySchedule() }
        }
        .onChange(of: breeze) { preferences.ambience = breeze }
        .onDisappear { cleanUp() }
        .onChange(of: phase) { if phase == .background { cleanUp() } }
        .onChange(of: parent.isOpen) { if !parent.isOpen { cleanUp() } }
    }

    private func applySchedule() {
        if schedule == "tonight",
           let end = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 6, minute: 0), matchingPolicy: .nextTime) {
            preferences.closingScope = String(end.timeIntervalSince1970)
        } else {
            preferences.closingScope = schedule
        }
    }

    private func start() {
        listen?.stop()
        draft = nil
        capture = Task { @MainActor in
            parent.refresh()
            guard parent.isOpen && consent else { capture = nil; return }
            let allowed = await AVAudioApplication.requestRecordPermission()
            if Task.isCancelled { return }
            parent.refresh()
            guard allowed, parent.isOpen else { message = "请确认家长身份并允许使用麦克风。"; capture = nil; return }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
                try session.setActive(true)
                let device = try AVAudioRecorder(url: file, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24000, AVNumberOfChannelsKey: 1
                ])
                guard device.record(forDuration: 30) else { throw CocoaError(.fileWriteUnknown) }
                recorder = device
                message = "正在录音，30 秒后自动停止。"
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled { finish() }
            } catch {
                try? FileManager.default.removeItem(at: file)
                cleanUp()
                message = "录制失败，请检查麦克风后重试。"
            }
        }
    }

    private func finish() {
        guard let recorder else { return }
        recorder.stop()
        let data = try? Data(contentsOf: recorder.url)
        cleanUp()
        guard let data, let player = try? AVAudioPlayer(data: data), (5...30.1).contains(player.duration)
        else { message = "请录制 5 到 30 秒的留言。"; return }
        draft = data
        message = "先试听，满意再保存。"
    }

    private func play() {
        do {
            let data = try draft ?? Data(contentsOf: fileURL)
            let player = try AVAudioPlayer(data: data)
            guard player.play() else { throw CocoaError(.fileReadUnknown) }
            listen = player
        } catch { message = "暂时无法试听，请重新录制。" }
    }

    private func save(_ data: Data) {
        parent.refresh()
        guard parent.isOpen && consent else { message = "请先确认录音授权。"; return }
        do {
            let file = fileURL
            var folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var settings = URLResourceValues()
            settings.isExcludedFromBackup = true
            try folder.setResourceValues(settings)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            draft = nil
            if storyID == nil { choice = "local" }
            hasClip = true
            message = "已保存在这台设备上。"
        } catch { message = "未能保存，请重试。" }
    }

    private func removeClip() {
        listen?.stop()
        do {
            try FileManager.default.removeItem(at: fileURL)
            if choice == "local" { choice = "off" }
            hasClip = false
            message = "本机录音已删除。"
        } catch { message = "删除失败，请重试。" }
    }

    private func cleanUp() {
        capture?.cancel()
        capture = nil
        recorder?.stop()
        recorder?.deleteRecording()
        recorder = nil
        listen?.stop()
        draft = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
