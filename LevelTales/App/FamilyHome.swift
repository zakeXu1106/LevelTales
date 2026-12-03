import SwiftUI

struct FamilyHome: View {
    let modelAvailable: Bool
    var productScope = ProductScope.current
    @StateObject private var store = LibraryStore()
    @StateObject private var learning = LearningStore()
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
    @State private var adventure: AdventureProgress?
    @State private var portraitRevision = UUID()
    private let adventures = AdventureProgressRepository(preferences: .standard)

    var body: some View {
        NavigationStack {
            Group {
                if pendingDeletion || pendingLocalDeletion || !pendingRemoteDeletion.isEmpty {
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
        .id(navigationRevision)
        .environmentObject(parentSession)
        .task(id: store.family?.profileID) {
            await checkAccountDeletionThenLoadProfile()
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
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let visit = store.visits.first(where: { $0.profileID == profile && $0.remoteScope == nil && $0.finishedAt == nil }),
                   let book = store.books.first(where: { $0.versionID == visit.versionID }) {
                    NavigationLink {
                        LibraryReaderView(store: store, book: book)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("继续播放", systemImage: "play.circle.fill").font(.headline)
                            Text(book.title).font(.title2.bold())
                            Text("第 \(visit.page + 1) 页 / 共 \(book.pages.count) 页").font(.subheadline)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20)
                        .foregroundStyle(.white)
                        .background(forest, in: RoundedRectangle(cornerRadius: 24))
                    }.buttonStyle(.plain)
                }
                readAlongShelf("内置绘本", books: store.books.filter { ReadAlongBook.title($0.versionID) != nil })
                ParentAccessLink("AI 生成一本", systemImage: "sparkles") { readAlongCreation }
                    .buttonStyle(SproutButtonStyle(color: .sunshine, wide: true))
                readAlongShelf("我的书架", books: store.books.filter { $0.shelvedAt != nil })
                ParentAccessLink("声音管理", systemImage: "waveform") { FamilyVoiceView() }
                    .buttonStyle(SproutButtonStyle(color: .lilac, wide: true))
            }
            .padding(20)
            .frame(maxWidth: 650)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("小芽英语 · 声音伴读")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ParentAccessLink("家长空间", systemImage: "person.2") { readAlongParentSpace }
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    private func readAlongShelf(_ title: String, books: [LibraryBook]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if books.isEmpty {
                Text("收藏或创作的绘本会出现在这里。").foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                    ForEach(books, id: \.versionID) { book in
                        NavigationLink {
                            LibraryReaderView(store: store, book: book)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                StoryPageArtwork(profileID: profile, bookID: book.id, versionID: book.versionID,
                                                 page: 0, fallbackStyle: book.art)
                                Text(book.title).font(.headline)
                                Text("\(book.languageLabel) · \(book.category)").font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(.background, in: RoundedRectangle(cornerRadius: 16))
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var readAlongCreation: some View { ReadAlongStudioView(store: store) }

    private var readAlongParentSpace: some View {
        List {
            NavigationLink("声音管理") { FamilyVoiceView() }
            NavigationLink("管理绘本") { LibraryView(store: store) }
            NavigationLink("收听设置") { ReadAlongListeningSettings() }
            NavigationLink("宝宝档案（选填）") { ProfileView(store: store) }
            NavigationLink("家庭账号") { FamilySignInView(onAccountDeleted: clearDeletedAccount) }
            NavigationLink("购买与恢复") { ReadAlongPurchaseView(purchase: purchase) }
        }
        .navigationTitle("家长空间")
    }

    private func home(_ progress: AdventureProgress) -> some View {
        ScrollView {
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
        try AdventurePortraitDisk.delete(for: profile)
        guard learning.clearLearning() else { throw LocalCleanupError.unavailable }
        LearningReadingDefinition.clear()
        adventures.remove(profile: profile)
        for key in UserDefaults.standard.dictionaryRepresentation().keys
            where key.hasPrefix("xiaoya.family.edition|") || key.hasPrefix("xiaoya.family.book|") {
            UserDefaults.standard.removeObject(forKey: key)
        }
        try store.resetFamilyData()
        adventure = nil
        parentSession.lock()
        navigationRevision = UUID()
        refreshPortrait()
    }

    private func checkAccountDeletionThenLoadProfile() async {
        guard !pendingDeletion, !AccountDeletionLocalCleanup.requestInFlight else { return }
        if AccountDeletionLocalCleanup.isPending || AccountDeletionLocalCleanup.hasUnconfirmedRequest {
            pendingDeletion = true
            deletionRetryFailed = false
            defer { pendingDeletion = false }
            do {
                if !AccountDeletionLocalCleanup.isPending { _ = try await AccountDeletionLocalCleanup.recoverReceipt() }
                if AccountDeletionLocalCleanup.isPending {
                    FamilyVoiceClient.shared.disconnect()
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
