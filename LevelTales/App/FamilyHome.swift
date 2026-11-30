import SwiftUI

struct FamilyHome: View {
    let modelAvailable: Bool
    @StateObject private var store = LibraryStore()
    @StateObject private var parentSession = ParentSession()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        LibraryView(store: store)
                    } label: {
                        VStack(alignment: .leading, spacing: 14) {
                            LibraryIllustration(style: "garden", page: 2)
                                .accessibilityHidden(true)
                            Text("读绘本")
                                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                            Text("挑一本书，和孩子一起读。")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 14)
                    }
                    NavigationLink {
                        DailyPlanView(store: store)
                    } label: {
                        Label("今日共读计划", systemImage: "calendar")
                    }
                }
                Section {
                    ParentAccessLink("家长空间", systemImage: "person.2") {
                        List {
                            Section("创作与声音") {
                                NavigationLink {
                                    if modelAvailable {
                                        StoryStudioView(store: store)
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
                            Section("我的家庭") {
                                NavigationLink("宝宝月龄") { ProfileView(store: store) }
                                NavigationLink("共读记录") { GrowthView(store: store) }
                            }
                        }
                        .navigationTitle("家长空间")
                    }
                }
            }
            .navigationTitle("小芽英语")
        }
        .environmentObject(parentSession)
        .onChange(of: phase) { _, phase in
            parentSession.sceneChanged(phase)
        }
    }
}
