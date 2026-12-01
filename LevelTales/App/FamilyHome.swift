import SwiftUI

struct FamilyHome: View {
    let modelAvailable: Bool
    @StateObject private var store = LibraryStore()
    @StateObject private var learning = LearningStore()
    @StateObject private var purchase = LearningPurchases()
    @StateObject private var parentSession = ParentSession()
    @Environment(\.scenePhase) private var phase
    @State private var loadedProfile: UUID?
    @State private var adventure: AdventureProgress?
    private let adventures = AdventureProgressRepository(preferences: .standard)

    var body: some View {
        NavigationStack {
            Group {
                if store.family == nil {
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
        .environmentObject(parentSession)
        .task(id: store.family?.profileID) {
            let profile = store.family?.profileID
            adventure = profile.flatMap { adventures.load(profile: $0) }
            loadedProfile = profile
        }
        .onChange(of: phase) { _, phase in
            parentSession.sceneChanged(phase)
        }
    }

    private func home(_ progress: AdventureProgress) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                NavigationLink {
                    AdventureAvatarView(avatar: progress.avatar, save: changeAvatar)
                } label: {
                    HStack(spacing: 13) {
                        AdventureAvatarBadge(avatar: progress.avatar, size: 56, apron: progress.next == nil)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.family?.nickname.isEmpty == false ? "你好，\(store.family?.nickname ?? "")" : "我的角色")
                                .font(.headline)
                            Text("更换主人公").font(.footnote)
                        }
                        Spacer()
                        Image(systemName: "pencil").accessibilityHidden(true)
                    }
                }
                .buttonStyle(SproutButtonStyle(color: .lilac, wide: true))
                if let next = progress.next {
                    NavigationLink {
                        BreakfastChallengeView(level: next, avatar: progress.avatar,
                                               ageBand: store.learningAgeBand, experience: progress.experience,
                                               finish: finishLevel)
                    } label: {
                        SproutTileLabel(title: "继续闯关 · 第 \(next.rawValue + 1) 关", symbol: "flag.fill")
                    }
                    .buttonStyle(SproutButtonStyle(color: .sunshine, wide: true))
                }
                NavigationLink {
                    // Resolve against the live state so completing a challenge updates the map.
                    BreakfastMapView(progress: Binding(get: { adventure ?? progress }, set: { _ in }),
                                     ageBand: store.learningAgeBand, finish: finishLevel)
                } label: {
                    SproutTileLabel(title: "早餐小厨房地图", symbol: "map.fill")
                }
                .buttonStyle(SproutButtonStyle(color: .sky, wide: true))
                NavigationLink {
                    LibraryView(store: store)
                } label: {
                    VStack(alignment: .leading, spacing: 12) {
                        LibraryIllustration(style: "garden", page: 2)
                            .accessibilityHidden(true)
                        SproutTileLabel(title: "读绘本", symbol: "book.fill")
                    }
                    .padding(.vertical, 3)
                }
                .buttonStyle(SproutButtonStyle(color: .mint, wide: true))

                if !learning.nickname.isEmpty || learning.level != nil {
                    LabeledContent(learning.nickname.isEmpty ? "英语级别" : "你好，\(learning.nickname)",
                                   value: learning.level?.label ?? "待定级")
                }
                NavigationLink {
                    LearningCurriculumView(library: store, store: learning)
                } label: {
                    SproutTileLabel(title: "分龄启蒙与亲子活动", symbol: "leaf.fill")
                }
                .buttonStyle(SproutButtonStyle(color: .sunshine, wide: true))
                NavigationLink {
                    DailyLearningView(library: store, store: learning)
                } label: {
                    SproutTileLabel(title: "今日学习与共读", symbol: "calendar")
                }
                .buttonStyle(SproutButtonStyle(color: .sky, wide: true))
                NavigationLink {
                    LearningReadingHome(store: learning, purchase: purchase)
                } label: {
                    SproutTileLabel(title: "分级英语阅读", symbol: "text.book.closed.fill")
                }
                .buttonStyle(SproutButtonStyle(color: .lilac, wide: true))
                ParentAccessLink("家长空间", systemImage: "person.2") {
                    List {
                        Section("创作与声音") {
                            NavigationLink {
                                if modelAvailable {
                                    StoryStudioView(store: store, learning: learning)
                                } else {
                                    UnsupportedDeviceView(forStoryCreation: true)
                                }
                            } label: {
                                Label("创作家庭绘本", systemImage: "pencil.and.outline")
                            }
                            NavigationLink {
                                FamilyVoiceView()
                            } label: {
                                Label("家庭声音", systemImage: "waveform")
                            }
                        }
                        Section("英语学习") {
                            NavigationLink("英语定级") { LearningPlacementView(store: learning) }
                            NavigationLink("英语学习报告") { LearningReportView(store: learning) }
                            NavigationLink("闯关记录") { AdventureReportView(progress: adventure ?? progress) }
                            NavigationLink("成长趋势") { LearningGrowthView(learning: learning, library: store) }
                            NavigationLink("购买与恢复") { LearningPurchaseView(purchase: purchase) }
                        }
                        Section("我的家庭") {
                            NavigationLink("宝宝档案") { ProfileView(store: store) }
                            NavigationLink("主人公形象") {
                                AdventureAvatarView(avatar: progress.avatar, save: changeAvatar)
                            }
                            NavigationLink("家庭账号") { FamilySignInView() }
                            NavigationLink("共读记录") { GrowthView(store: store) }
                        }
                    }
                    .navigationTitle("家长空间")
                }
                .padding(.top, 4)
            }
            .padding(20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("小芽英语")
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
        if level == .story {
            let version = LibraryTemplate.breakfast.versionID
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
