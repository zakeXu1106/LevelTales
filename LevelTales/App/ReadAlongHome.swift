import Combine
@preconcurrency import Network
import SwiftUI

@MainActor
struct ReadAlongHome<Parent: View>: View {
    @ObservedObject var store: LibraryStore
    let avatar: AdventureAvatar
    @ViewBuilder let parent: () -> Parent
    @AppStorage(ReadAlongLanguageRange.dailyKey) private var dailyRange: ReadAlongLanguageRange = .all
    @AppStorage(ReadAlongLanguageRange.randomKey) private var randomRange: ReadAlongLanguageRange = .all
    @State private var randomBook: UUID?
    @AppStorage(ReadAlongLocalPreferences.bedtimeKey) private var bedtime = ReadAlongLocalPreferences.defaultBedtime
    @State private var tonight = [UUID]()
    @StateObject private var editions = ReadAlongEditions()
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var editorial = ReadAlongEditorial()
    @State private var activity = ReadAlongActivity()
    @State private var voiceWithoutBooks: String?
    @State private var reachable: Bool?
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
        .task { await watchConnectivity() }
        .alert("还没有这个声音的旁白", isPresented: Binding(get: { voiceWithoutBooks != nil }, set: {
            if !$0 { voiceWithoutBooks = nil }
        })) {
            Button("知道了", role: .cancel) { voiceWithoutBooks = nil }
        } message: {
            Text("\(voiceWithoutBooks ?? "家人")的声音已经准备好了。可以先选一本绘本，请家长在详情里生成旁白。")
        }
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
                                history: activity.recentBefore(date), at: date, range: dailyRange)
    }

    private func page(_ greeting: ReadAlongGreeting, evening: Bool, theme: SproutTheme, suggestion: UUID?) -> some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 24) {
                companion(greeting, theme: theme)
                creationActions
                dailyListening(suggested: books.first { $0.versionID == suggestion }, theme: theme)
                if evening { tonightListening }
                randomListening(theme)
                NavigationLink {
                    ReadAlongShelf(store: store, editions: editions, recommendation: suggestion) { ReadAlongStudioView(store: store) }
                } label: {
                    Label("查看全部绘本", systemImage: "books.vertical.fill").frame(maxWidth: .infinity)
                }.buttonStyle(ReadAlongJelly(compact: true))
                if !inProgress.isEmpty { shelf("继续收听", icon: "play.circle.fill", items: inProgress, theme: theme) }
                voiceWall(theme)
                ForEach(ReadAlongTopic.allCases) { topic in
                    let items = books.filter { ReadAlongTopic(category: $0.category) == topic }
                    shelf(topic.title, icon: topic.icon, items: Array(items.prefix(8)), theme: theme, accent: theme.color(for: topic)) {
                        ReadAlongShelf(store: store, editions: editions, topic: topic) { ReadAlongStudioView(store: store) }
                    }
                }
                languageEntries(theme, recommendation: suggestion)
                personalShelves
            }
            .padding(16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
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

    private func dailyListening(suggested: LibraryBook?, theme: SproutTheme) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("每日一本").font(SproutTheme.heading).accessibilityAddTraits(.isHeader)
            languageRangeChips($dailyRange)
            if let suggested {
                hero(suggested, theme: theme)
            } else {
                Text("今天这个语言范围暂时没有新的推荐，可以试试随机听。")
                    .font(SproutTheme.bookTitle)
            }
        }
    }

    private func randomListening(_ theme: SproutTheme) -> some View {
        let pool = randomRange.pool(books) { .init(locale: $0.language) }
        return VStack(alignment: .leading, spacing: 8) {
            languageRangeChips($randomRange)
                .accessibilityLabel("随机听的语言范围")
            Button {
                randomBook = pool.randomElement()?.versionID
            } label: {
                Label("随机听", systemImage: "shuffle").frame(maxWidth: .infinity)
            }
            .buttonStyle(ReadAlongJelly(compact: true))
            .disabled(pool.isEmpty)
            if pool.isEmpty {
                Text("这个语言范围暂时没有可听的故事。").font(SproutTheme.meta)
            }
        }
        .padding(14)
        .background(theme.card, in: RoundedRectangle(cornerRadius: SproutTheme.Radius.section))
    }

    private func languageRangeChips(_ value: Binding<ReadAlongLanguageRange>) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(ReadAlongLanguageRange.allCases) { option in
                    ReadAlongChip(title: option.title, icon: "books.vertical.fill", selected: value.wrappedValue == option) {
                        value.wrappedValue = option
                    }
                }
            }
        }.scrollIndicators(.hidden)
    }

    private func hero(_ book: LibraryBook, theme: SproutTheme) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                ReadAlongBookDetails(store: store, book: book).environment(\.sproutTheme, theme)
            } label: {
                HStack(spacing: 12) {
                    ReadAlongCover(book: book, profile: store.family?.profileID)
                        .frame(width: 102).accessibilityHidden(true)
                    Text(book.title).font(SproutTheme.bookTitle).lineLimit(2)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            NavigationLink {
                LibraryReaderView(store: store, book: book, autoplay: true)
            } label: {
                Label("开始听", systemImage: "play.fill").frame(maxWidth: .infinity)
            }.buttonStyle(ReadAlongJelly(tone: .orange))
        }
        .padding(14)
        .background(theme.cream, in: RoundedRectangle(cornerRadius: SproutTheme.Radius.section))
    }

    @ViewBuilder private var tonightListening: some View {
        if let first = tonightBooks.first ?? books.first(where: { ReadAlongTopic(category: $0.category) == .bedtime }) {
            HStack(spacing: 12) {
                NavigationLink {
                    ReadAlongBedtime(store: store, tonight: tonightBooks, suggestion: first)
                } label: {
                    Label("睡前仪式", systemImage: "moon.stars.fill").frame(maxWidth: .infinity)
                }.buttonStyle(ReadAlongJelly(compact: true))
                if tonightBooks.isEmpty {
                    ParentAccessLink("排今晚的书", systemImage: "list.bullet.circle.fill") { ReadAlongTonightEditor(store: store) }
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 48)
                }
            }
        }
    }

    private func voiceWall(_ theme: SproutTheme) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("家人声音墙").font(SproutTheme.heading).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(editions.voices) { voice in
                        if let (book, narration) = editions.latest(for: voice.voiceId, in: books) {
                            NavigationLink {
                                LibraryReaderView(store: store, book: book, autoplay: true, initialEdition: narration.editionId)
                            } label: { voiceBadge(voice.title, relation: voice.relation, theme: theme) }
                                .buttonStyle(.plain)
                        } else {
                            Button { voiceWithoutBooks = voice.title } label: {
                                voiceBadge(voice.title, relation: voice.relation, theme: theme)
                            }.buttonStyle(.plain)
                        }
                    }
                    if editions.voices.isEmpty {
                        addVoice(.mother, theme: theme)
                        addVoice(.father, theme: theme)
                    } else {
                        addVoice(.other, theme: theme)
                    }
                }.padding(.vertical, 3)
            }.scrollIndicators(.hidden)
        }
    }

    private func addVoice(_ relation: VoiceRelation, theme: SproutTheme) -> some View {
        ParentAccessLink(relation == .other ? "录一个" : relation.label + "录一个", systemImage: "plus.circle.fill") {
            if client.canManageVoices { VoiceEnrollmentView(initialRelation: relation) }
            else { FamilyVoiceView() }
        }
        .font(SproutTheme.meta)
        .frame(minWidth: 75, minHeight: 64)
        .padding(.horizontal, 7)
        .overlay(Capsule().strokeBorder(theme.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])))
    }

    private func voiceBadge(_ label: String, relation: VoiceRelation, theme: SproutTheme) -> some View {
        let icon: String
        switch relation {
        case .mother, .grandmother: icon = "person.crop.circle.fill"
        case .father, .grandfather: icon = "person.crop.circle.badge.checkmark"
        case .other: icon = "person.2.circle.fill"
        }
        return VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 36))
                .foregroundStyle(theme.ink)
                .frame(width: 50, height: 50)
                .background((relation == .mother || relation == .grandmother ? theme.chinese : theme.english).opacity(0.36), in: Circle())
            Text(label).font(SproutTheme.meta).lineLimit(1)
        }.frame(minWidth: 64, minHeight: 64)
    }

    private func shelf(_ title: String, icon: String, items: [LibraryBook], theme: SproutTheme) -> some View {
        shelf(title, icon: icon, items: items, theme: theme) {
            ReadAlongSimpleShelf(store: store, title: title, books: items)
        }
    }

    private func shelf<Destination: View>(_ title: String, icon: String, items: [LibraryBook], theme: SproutTheme, accent: Color? = nil,
                                          @ViewBuilder destination: () -> Destination) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 7) {
                    Image(systemName: icon).foregroundStyle(theme.ink)
                        .frame(width: 35, height: 35)
                        .background((accent ?? theme.green).opacity(0.34), in: Circle())
                        .accessibilityHidden(true)
                    Text(title)
                }.font(SproutTheme.heading).accessibilityAddTraits(.isHeader)
                Spacer()
                NavigationLink(destination: destination()) {
                    Label("看全部", systemImage: "arrow.right.circle.fill")
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 48)
                }.buttonStyle(.plain)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items, id: \.versionID) { book in
                        ReadAlongHomeTile(store: store, book: book, editions: editions.byBook[book.versionID, default: []],
                                          resume: title == "继续收听").frame(width: 150)
                    }
                    NavigationLink(destination: destination()) {
                        Label(items.isEmpty ? "看看这个主题" : "看全部", systemImage: "arrow.right.circle.fill")
                            .font(SproutTheme.bookTitle)
                            .frame(width: 130, height: items.isEmpty ? 58 : 108)
                            .modifier(SproutCard(radius: SproutTheme.Radius.book))
                    }.buttonStyle(.plain)
                }
                .padding(.vertical, 3)
            }.scrollIndicators(.hidden)
        }
    }

    private func languageEntries(_ theme: SproutTheme, recommendation: UUID?) -> some View {
        HStack(spacing: 12) {
            ForEach(ReadAlongLanguage.allCases) { language in
                let titles = books.filter { $0.isOriginalReadAlong && ReadAlongLanguage(locale: $0.language) == language }
                NavigationLink {
                    ReadAlongShelf(store: store, editions: editions, entryLanguage: language, recommendation: recommendation) { ReadAlongStudioView(store: store) }
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        Label(language.title, systemImage: "books.vertical.fill").font(SproutTheme.bookTitle)
                        Text("\(titles.count) 本").font(SproutTheme.meta)
                    }
                    .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading).padding(10)
                    .background((language == .chinese ? theme.chinese : theme.english).opacity(0.26),
                                in: RoundedRectangle(cornerRadius: SproutTheme.Radius.section))
                }.buttonStyle(.plain)
            }
        }
    }

    private func watchConnectivity() async {
        let monitor = NWPathMonitor()
        let updates = AsyncStream<Bool> { continuation in
            monitor.pathUpdateHandler = { @Sendable path in continuation.yield(path.status == .satisfied) }
            continuation.onTermination = { @Sendable _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "LevelTales.ReadAlongConnectivity"))
        }
        for await status in updates { reachable = status }
    }

    private var creationActions: some View {
        VStack(spacing: 12) {
            ParentAccessLink("编一个我的故事", systemImage: "paintbrush.fill", readAlongTone: .purple,
                             featureDetail: reachable == false ? "联网后可以编故事"
                                : client.connected ? "AI 写故事、画插图" : "连接家庭服务后可创作",
                             mascot: .point) {
                if reachable == false {
                    ContentUnavailableView("联网后可以编故事", systemImage: "wifi.slash")
                } else { ReadAlongStudioView(store: store) }
            }
            ParentAccessLink("录一个家人的声音", systemImage: "mic.fill", readAlongTone: .green,
                             featureDetail: reachable == false ? "联网后可以录音"
                                : client.connected ? "请家人本人录音授权" : "连接家庭服务后可录音") {
                if reachable == false {
                    ContentUnavailableView("联网后可以录音", systemImage: "wifi.slash")
                } else if client.canManageVoices { VoiceEnrollmentView() }
                else { FamilyVoiceView() }
            }
        }
    }

    private var personalShelves: some View {
        HStack(spacing: 12) {
            NavigationLink {
                ReadAlongShelf(store: store, editions: editions, favoritesOnly: true) { ReadAlongStudioView(store: store) }
            } label: {
                shelfShortcut("我的书架", count: books.filter { $0.shelvedAt != nil }.count, icon: "books.vertical.fill")
            }.buttonStyle(.plain)
            NavigationLink {
                ReadAlongStars(activity: activity, books: store.books)
            } label: {
                shelfShortcut("故事星", count: activity.stars.count, icon: "star.fill")
            }.buttonStyle(.plain)
        }
    }

    private func shelfShortcut(_ title: String, count: Int, icon: String) -> some View {
        VStack(spacing: 4) {
            Label(title, systemImage: icon).font(SproutTheme.bookTitle)
            Text("\(count)").font(SproutTheme.meta)
        }
        .frame(maxWidth: .infinity, minHeight: 64)
        .modifier(SproutCard())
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

struct ReadAlongSimpleShelf: View {
    @ObservedObject var store: LibraryStore
    let title: String
    let books: [LibraryBook]
    @Environment(\.sproutTheme) private var theme

    var body: some View {
        ScrollView {
            if books.isEmpty {
                SproutMessage(text: "这里还没有故事，一起编一本吧。")
                ParentAccessLink("编一本我的故事", systemImage: "sparkles", readAlongTone: .purple) {
                    ReadAlongStudioView(store: store)
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), spacing: 12)], spacing: 12) {
                    ForEach(books, id: \.versionID) { book in ReadAlongHomeTile(store: store, book: book) }
                }.padding(16)
            }
        }
        .foregroundStyle(theme.ink)
        .background(theme.background.ignoresSafeArea())
        .navigationTitle(title)
        .toolbar(.visible, for: .navigationBar)
    }
}

struct ReadAlongTonightEditor: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var selected = [UUID]()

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
                            Text(book.title)
                            Spacer()
                            if let order = selected.firstIndex(of: book.versionID) {
                                Text("\(order + 1)").font(.headline.monospacedDigit())
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("今晚的书")
        .onAppear {
            if let profile = store.family?.profileID { selected = ReadAlongLocalPreferences(profile: profile).tonight }
        }
    }
}
