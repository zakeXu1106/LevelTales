import Combine
import SwiftUI

@MainActor
struct ReadAlongHome<Parent: View>: View {
    @ObservedObject var store: LibraryStore
    let avatar: AdventureAvatar
    @ViewBuilder let parent: () -> Parent
    @AppStorage(ReadAlongLanguageRange.dailyKey) private var listeningRange: ReadAlongLanguageRange = ReadAlongLanguageRange.initialValue()
    @State private var randomBook: UUID?
    @AppStorage(ReadAlongLocalPreferences.bedtimeKey) private var bedtime = ReadAlongLocalPreferences.defaultBedtime
    @State private var tonight = [UUID]()
    @StateObject private var editions = ReadAlongEditions()
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var editorial = ReadAlongEditorial()
    @State private var activity = ReadAlongActivity()
    @Environment(\.scenePhase) private var scene

    private var books: [LibraryBook] { store.playableReadAlongBooks(signedIn: client.catalogSignedIn) }
    private var tonightBooks: [LibraryBook] {
        tonight.compactMap { version in books.first { $0.versionID == version } }
    }
    private var inProgress: [LibraryBook] {
        var shown = Set<UUID>()
        return store.visits.compactMap { visit in
            guard visit.profileID == store.family?.profileID, visit.remoteScope == nil,
                  visit.finishedAt == nil, visit.position > 0 || visit.page > 0,
                  let book = books.first(where: { $0.versionID == visit.versionID }),
                  !activity.stars.contains(book.id), shown.insert(book.id).inserted else { return nil }
            return book
        }.prefix(5).map { $0 }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: context.date)
            let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            let greeting = ReadAlongGreeting.at(minute: minute, bedtime: bedtime)
            let theme: SproutTheme = greeting == .bedtime ? .bedtime : .day
            let suggestion = recommendation(on: context.date)
            page(greeting, evening: minute >= 17 * 60 || greeting == .bedtime, theme: theme, suggestion: suggestion)
                .environment(\.sproutTheme, theme)
                .background(theme.background.ignoresSafeArea())
        }
        .navigationDestination(item: $randomBook) { version in
            if let book = books.first(where: { $0.versionID == version }) {
                LibraryReaderView(store: store, book: book, autoplay: true)
            }
        }
        .navigationTitle("小芽伴读")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)) { _ in
            refreshTonight()
        }
        .onAppear(perform: refreshTonight)
        .onChange(of: client.generation) { editions.clear(); editorial = .init() }
        .task(id: editorialKey) {
            guard client.connected, scene == .active else { return }
            if let result = try? await client.decode(ReadAlongEditorial.self, "/read-along/discovery"),
               !Task.isCancelled { editorial = result }
        }
        .onChange(of: client.editionChange) { editions.clear() }
        .task(id: editionKey) {
            if scene == .active { await editions.reload(books, client: client) }
        }
    }

    private var editorialKey: String { "\(client.connected)|\(client.generation)|\(scene)" }

    private var editionKey: String {
        "\(client.generation)|\(client.editionChange)|\(client.connected)|\(scene)|" + books.map { $0.versionID.uuidString }.joined()
    }

    private func recommendation(on date: Date) -> UUID? {
        let candidates = books.compactMap { book -> ReadAlongEditorial.Candidate? in
            guard book.isOriginalReadAlong else { return nil }
            let age: ReadAlongAgeFilter = book.maxAgeMonths < 36 ? .younger : book.minAgeMonths >= 36 ? .older : .all
            return .init(id: book.id, revision: book.versionID, language: .init(locale: book.language), age: age)
        }
        return editorial.choose(from: candidates, age: .init(months: store.ageMonths),
                                history: activity.recentBefore(date), at: date, range: listeningRange)
    }

    private func page(_ greeting: ReadAlongGreeting, evening: Bool, theme: SproutTheme, suggestion: UUID?) -> some View {
        let daily = books.first { $0.versionID == suggestion }
        let continuing = inProgress.first
        let featured = continuing ?? (evening ? tonightBooks.first : nil) ?? daily ?? books.first
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 22) {
                companion(greeting, theme: theme)
                if let featured {
                    listeningCard(featured, continuing: continuing != nil, evening: evening, theme: theme)
                } else {
                    SproutMessage(text: "还没有可听的绘本。", pose: .holdBook)
                }
                shelfSection(theme, recommendation: suggestion)
                discovery(daily, theme: theme)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .safeAreaPadding(.bottom, 16)
        .scrollBounceBehavior(.always, axes: .vertical)
        .foregroundStyle(theme.ink)
    }

    private func companion(_ greeting: ReadAlongGreeting, theme: SproutTheme) -> some View {
        HStack(spacing: 12) {
            NavigationLink {
                ReadAlongShelf(store: store, editions: editions, favoritesOnly: true) { ReadAlongStudioView(store: store) }
            } label: {
                AdventurePortraitBadge(profile: store.family?.profileID, avatar: avatar, size: 54, apron: false)
                    .frame(width: 54, height: 60)
            }.buttonStyle(.plain).accessibilityLabel("我的书架")
            let name = store.family?.nickname.nonEmpty ?? "小朋友"
            let message = editorial.greetings[greeting.rawValue] ?? greeting.message
            Button {
                SproutFeedback.shared.say(name + "，" + message, theme: theme, allowAtNight: true)
            } label: {
                HStack(spacing: 6) {
                    SproutMascot(pose: greeting == .bedtime ? .sleep : .wave, size: 62)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(SproutTheme.heading)
                        Text(message).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 84)
                .padding(.trailing, 6)
                .background(theme.card, in: RoundedRectangle(cornerRadius: SproutTheme.Radius.book))
            }.buttonStyle(.plain)
            ParentAccessLink("家长空间", systemImage: "shield.fill", iconOnly: true, destination: parent)
                .tint(theme.secondary)
        }
    }

    private func listeningCard(_ book: LibraryBook, continuing: Bool, evening: Bool, theme: SproutTheme) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(continuing ? "继续听" : evening ? "今晚听什么" : "现在听什么")
                    .font(SproutTheme.heading).accessibilityAddTraits(.isHeader)
                Spacer()
                ParentAccessLink("排今晚的书", systemImage: "list.bullet", iconOnly: true, sheetTheme: theme) {
                    ReadAlongTonightEditor(store: store)
                }.buttonStyle(.plain)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    ReadAlongCover(book: book, profile: store.family?.profileID).frame(width: 118)
                    Text(book.title).font(.title2.bold()).fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    ReadAlongCover(book: book, profile: store.family?.profileID)
                    Text(book.title).font(.title2.bold())
                }
            }
            NavigationLink {
                LibraryReaderView(store: store, book: book, autoplay: true)
            } label: {
                Label(evening && !continuing ? "听完这本就睡觉" : "开始听", systemImage: "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .font(SproutTheme.bookTitle)
                    .foregroundStyle(SproutTheme.hex(0x2B2519))
                    .background(theme.homeAction, in: Capsule())
            }.buttonStyle(.plain)
            NavigationLink {
                ReadAlongBedtime(store: store, tonight: tonightBooks, suggestion: book)
            } label: {
                Label("睡前仪式", systemImage: "moon.stars.fill").font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }.buttonStyle(.plain)
        }.padding(16).modifier(SproutCard())
    }

    private func shelfSection(_ theme: SproutTheme, recommendation: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("书架").font(SproutTheme.heading).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { shelfLinks(theme, recommendation: recommendation) }.fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 8) { shelfLinks(theme, recommendation: recommendation) }
            }
            HStack(spacing: 8) {
                NavigationLink {
                    ReadAlongCreationHub(store: store)
                } label: { shortcut("创作", icon: "paintbrush.fill", theme: theme) }.buttonStyle(.plain)
                NavigationLink {
                    ReadAlongStars(activity: activity, books: store.books)
                } label: { shortcut("故事星", icon: "star.fill", theme: theme) }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func shelfLinks(_ theme: SproutTheme, recommendation: UUID?) -> some View {
        shelfLink("中文馆", language: .chinese, recommendation: recommendation, theme: theme)
        shelfLink("英文馆", language: .english, recommendation: recommendation, theme: theme)
        shelfLink("全部书架", language: nil, recommendation: recommendation, theme: theme)
    }

    private func shelfLink(_ title: String, language: ReadAlongLanguage?, recommendation: UUID?, theme: SproutTheme) -> some View {
        NavigationLink {
            ReadAlongShelf(store: store, editions: editions, entryLanguage: language, recommendation: recommendation) {
                ReadAlongStudioView(store: store)
            }
        } label: {
            shortcut(title, icon: "books.vertical.fill", theme: theme)
        }.buttonStyle(.plain)
    }

    private func shortcut(_ title: String, icon: String, theme: SproutTheme) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .foregroundStyle(theme.ink)
            .background(theme.secondarySurface, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(theme.outline).allowsHitTesting(false) }
    }

    private func discovery(_ daily: LibraryBook?, theme: SproutTheme) -> some View {
        let pool = listeningRange.pool(books) { .init(locale: $0.language) }
        return VStack(alignment: .leading, spacing: 10) {
            Text("发现").font(SproutTheme.heading).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { discoveryChips(theme) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { discoveryChips(theme) }
            }.accessibilityElement(children: .contain)
                .accessibilityLabel("每日一本与随机听的语言范围")
            if let daily {
                NavigationLink {
                    ReadAlongBookDetails(store: store, book: daily)
                } label: {
                    shortcut("每日一本 · " + daily.title, icon: "sun.max.fill", theme: theme)
                }.buttonStyle(.plain)
            } else {
                Text("这个范围暂时没有新的每日推荐。").font(SproutTheme.meta).foregroundStyle(theme.secondary)
            }
            if !pool.isEmpty {
                Button {
                    randomBook = pool.randomElement()?.versionID
                } label: { shortcut("随机听", icon: "shuffle", theme: theme) }.buttonStyle(.plain)
            } else {
                Text("这个范围暂时没有可随机播放的绘本。").font(SproutTheme.meta).foregroundStyle(theme.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).modifier(SproutCard())
    }

    private func discoveryChips(_ theme: SproutTheme) -> some View {
        ForEach(ReadAlongLanguageRange.allCases) { option in
            Button {
                listeningRange = option
            } label: {
                Text(option.title).font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .foregroundStyle(theme.ink)
                    .background(listeningRange == option ? theme.selectionSurface : theme.secondarySurface, in: Capsule())
                    .overlay { Capsule().strokeBorder(theme.outline).allowsHitTesting(false) }
            }.buttonStyle(.plain)
                .accessibilityAddTraits(listeningRange == option ? .isSelected : [])
        }
    }

    private func refreshTonight() {
        if let profile = store.family?.profileID {
            let preferences = ReadAlongLocalPreferences(profile: profile)
            activity = preferences.activity
            let next = preferences.tonight
            if next != tonight { tonight = next }
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

extension LibraryStore {
    var readAlongBooks: [LibraryBook] {
        books.filter { book in
            ReadAlongBook.title(book.versionID) != nil ||
                (book.shelvedAt != nil && !LibraryTemplate.adventures.contains { $0.versionID == book.versionID })
        }
    }

    func playableReadAlongBooks(signedIn: Bool) -> [LibraryBook] {
        readAlongBooks.filter {
            ReadAlongCatalogAccess.permits($0.versionID, bundled: $0.isOriginalReadAlong, signedIn: signedIn)
        }
    }

}

struct ReadAlongCover: View {
    let book: LibraryBook
    let profile: UUID?

    var body: some View {
        StoryPageArtwork(profileID: profile, bookID: book.id, versionID: book.versionID, page: 0, fallbackStyle: book.art)
            .allowsHitTesting(false)
    }
}

struct ReadAlongCreationHub: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var client = FamilyVoiceClient.shared
    @StateObject private var editions = ReadAlongEditions()

    var body: some View {
        List {
            ParentAccessLink("编一个我的故事", systemImage: "paintbrush.fill") { ReadAlongStudioView(store: store) }
            ParentAccessLink("录一个家人的声音", systemImage: "mic.fill") {
                if client.canManageVoices { VoiceEnrollmentView() }
                else { FamilyVoiceView() }
            }
            NavigationLink("我的作品") {
                ReadAlongShelf(store: store, editions: editions, creationsOnly: true) { ReadAlongStudioView(store: store) }
            }
            ParentAccessLink("声音管理", systemImage: "waveform") { FamilyVoiceView() }
        }
        .navigationTitle("创作")
        .toolbar(.visible, for: .navigationBar)
        .task(id: client.editionChange) {
            await editions.reload(store.playableReadAlongBooks(signedIn: client.catalogSignedIn), client: client)
        }
    }
}

struct ReadAlongTonightEditor: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var selected = [UUID]()
    @Environment(\.sproutTheme) private var theme

    var body: some View {
        List {
            Section("按今晚想听的顺序选择") {
                ForEach(store.playableReadAlongBooks(signedIn: client.catalogSignedIn), id: \.versionID) { book in
                    Button {
                        if selected.contains(book.versionID) { selected.removeAll { $0 == book.versionID } }
                        else { selected.append(book.versionID) }
                        if let profile = store.family?.profileID {
                            ReadAlongLocalPreferences(profile: profile).tonight = selected
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(book.title).font(SproutTheme.bookTitle).foregroundStyle(theme.ink)
                                Text("\(book.languageLabel) · " + ReadAlongDuration.label(book, profile: store.family?.profileID))
                                    .font(SproutTheme.meta).foregroundStyle(theme.secondary)
                            }
                            Spacer()
                            if let order = selected.firstIndex(of: book.versionID) {
                                Label("第 \(order + 1) 本", systemImage: "checkmark.circle.fill")
                                    .font(SproutTheme.meta).foregroundStyle(theme.ink)
                            }
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(theme.card)
                    .listRowSeparatorTint(theme.outline)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background.ignoresSafeArea())
        .foregroundStyle(theme.ink)
        .toolbarColorScheme(theme.scheme, for: .navigationBar)
        .navigationTitle("今晚的书")
        .onAppear {
            if let profile = store.family?.profileID { selected = ReadAlongLocalPreferences(profile: profile).tonight }
        }
    }
}
