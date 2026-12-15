import SwiftUI

struct ReadAlongBedtime: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var client = FamilyVoiceClient.shared
    let tonight: [LibraryBook]
    let suggestion: LibraryBook
    @State private var choice: LibraryBook?
    @State private var playlist = false
    @State private var showTimer = false
    @State private var playback: Selection?
    private let theme = SproutTheme.bedtime

    private struct Selection: Identifiable {
        let id = UUID()
        let book: LibraryBook
        let following: [UUID]
        let minutes: Int
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if showTimer { timing } else { selection }
            }.padding(18).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }
        .foregroundStyle(theme.ink)
        .background(theme.background.ignoresSafeArea())
        .environment(\.sproutTheme, theme)
        .navigationTitle("睡前故事")
        .toolbar(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .fullScreenCover(item: $playback) { plan in
            NavigationStack {
                LibraryReaderView(store: store, book: plan.book, autoplay: true, following: plan.following,
                                  bedtimeMinutes: plan.minutes)
            }
            .environment(\.sproutTheme, theme)
            .preferredColorScheme(theme.scheme)
            .presentationBackground(theme.background)
        }
        .onAppear { if choice == nil { choice = suggestion } }
    }

    private var selection: some View {
        Group {
            SproutMessage(text: "今晚，我们听什么？", pose: .sleep)
            if !tonight.isEmpty {
                ReadAlongChip(title: "听今晚列表 · \(tonight.count) 本", icon: "list.bullet", selected: playlist) {
                    playlist = true
                    choice = tonight.first
                }
            }
            Text("只听这本").font(.headline)
            ForEach(selectable, id: \.versionID) { book in
                ReadAlongChip(title: book.title, icon: "book.fill", selected: !playlist && choice?.versionID == book.versionID) {
                    playlist = false
                    choice = book
                }
            }
            Button("选一个定时", systemImage: "moon.stars.fill") { showTimer = true }
                .buttonStyle(ReadAlongJelly())
                .disabled(choice == nil)
        }
    }

    private var selectable: [LibraryBook] {
        let playable = store.playableReadAlongBooks(signedIn: client.fullCatalogAccess)
        let books = playable.filter { ReadAlongTopic(category: $0.category) == .bedtime }
        if books.contains(where: { $0.versionID == suggestion.versionID }) { return books }
        return playable.contains(where: { $0.versionID == suggestion.versionID }) ? [suggestion] + books : books
    }

    private var timing: some View {
        Group {
            SproutMessage(text: "听多久就睡觉？", pose: .sleep)
            ForEach([15, 30, 45, 0], id: \.self) { minutes in
                Button {
                    guard let choice else { return }
                    let queue = ReadAlongHomePresentation.following(playlist: playlist, tonight: tonight.map(\.versionID))
                    playback = Selection(book: choice, following: queue,
                                         minutes: minutes)
                } label: {
                    Label(minutes == 0 ? (playlist ? "播完列表" : "播完这本") : "\(minutes) 分钟", systemImage: "moon.fill")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(ReadAlongJelly())
            }
            Button("回去选书", systemImage: "arrow.left.circle.fill") { showTimer = false }
                .frame(minHeight: 48)
        }
    }
}
