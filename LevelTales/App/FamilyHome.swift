import SwiftUI

struct FamilyHome: View {
    let modelAvailable: Bool
    @StateObject private var store = LibraryStore()
    @StateObject private var learning = LearningStore()
    @StateObject private var purchase = LearningPurchases()
    @StateObject private var parentSession = ParentSession()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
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
                                NavigationLink("成长趋势") { LearningGrowthView(learning: learning, library: store) }
                                NavigationLink("购买与恢复") { LearningPurchaseView(purchase: purchase) }
                            }
                            Section("我的家庭") {
                                NavigationLink("宝宝月龄") { ProfileView(store: store) }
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
        .environmentObject(parentSession)
        .onChange(of: phase) { _, phase in
            parentSession.sceneChanged(phase)
        }
    }
}
