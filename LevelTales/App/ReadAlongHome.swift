import Combine
import SwiftUI
import UIKit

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
    @Environment(\.dynamicTypeSize) private var typeSize

    private var books: [LibraryBook] { store.playableReadAlongBooks(signedIn: client.catalogSignedIn) }
    private var tonightBooks: [LibraryBook] {
        tonight.compactMap { version in books.first { $0.versionID == version } }
    }
    private var inProgress: ReadingVisit? {
        guard let profile = store.family?.profileID else { return nil }
        let eligible = Set(books.map(\.versionID))
        return store.visits.first { visit in
            visit.profileID == profile && visit.remoteScope == nil &&
                visit.finishedAt == nil && (visit.position > 0 || visit.page > 0) &&
                eligible.contains(visit.versionID)
        }
    }

    private let ink = SproutTheme.hex(0x1D382D)
    private let muted = SproutTheme.hex(0x56695E)
    private let paper = SproutTheme.hex(0xFAF7EF)
    private let card = SproutTheme.hex(0xFFFDF8)
    private let accent = SproutTheme.hex(0x215847)
    private let rule = SproutTheme.hex(0xDBE1D7)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: context.date)
            let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            let greeting = ReadAlongGreeting.at(minute: minute, bedtime: bedtime)
            let suggestion = recommendation(on: context.date)
            page(greeting, evening: ReadAlongHomePresentation.usesBedtime(minute: minute, bedtime: bedtime),
                 suggestion: suggestion)
                .background(paper.ignoresSafeArea())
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
        .onChange(of: store.family?.profileID) { refreshTonight() }
        .onChange(of: client.generation) { editions.clear(); editorial = .init() }
        .task(id: editorialKey) {
            guard client.connected, scene == .active else { return }
            await syncRemovedWorks()
            if let result = try? await client.decode(ReadAlongEditorial.self, "/read-along/discovery"),
               !Task.isCancelled { editorial = result }
        }
        .onChange(of: client.editionChange) { editions.clear() }
        .task(id: editionKey) {
            if scene == .active { await editions.reload(books, client: client) }
        }
    }

    private struct Removed: Decodable { let versions: [UUID] }

    private func syncRemovedWorks() async {
        guard let owner = client.narrationCacheScope, store.books.contains(where: { $0.cloudOwner == owner }),
              let removed = try? await client.decode(Removed.self, "/read-along/removed"),
              !Task.isCancelled, client.narrationCacheScope == owner else { return }
        for version in removed.versions {
            do { try store.removeDownload(version, owner: owner) }
            catch { store.message = "云端作品已删除，本机清理未完成，请重新打开应用重试。" }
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

    private func page(_ greeting: ReadAlongGreeting, evening: Bool, suggestion: UUID?) -> some View {
        let resume = inProgress
        let familyBook = books.first { item in
            guard !item.isOriginalReadAlong, listeningRange.includes(.init(locale: item.language)) else { return false }
            let preferred = item.preferredNarration(profile: store.family?.profileID)
            if let preferred, preferred != "device" {
                return client.offlineNarration(preferred, book: item.readAlongVoiceBook) != nil
            }
            return ReadAlongApprovedAudio.hasEdition(item.approvedNarration)
        }
        let revision = ReadAlongHomePresentation.featured(visible: books.map(\.versionID), unfinished: resume?.versionID,
                                                         tonight: tonight, daily: familyBook?.versionID ?? suggestion, evening: evening)
        let daily = books.first { $0.versionID == suggestion }
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 17) {
                header(evening: evening)
                if let featured = books.first(where: { $0.versionID == revision }) {
                    listeningCard(featured, resume: resume, evening: evening)
                } else {
                    Text("还没有可听的绘本。").foregroundStyle(muted)
                }
                sources()
                NavigationLink { shelf(suggestion) } label: {
                    sourceCard("选一本绘本", detail: "中英文故事馆", icon: "books.vertical")
                }.buttonStyle(.plain).accessibilityIdentifier("readAlong.existingBooks")
                NavigationLink {
                    ReadAlongShelf(store: store, editions: editions, creationsOnly: true) { ReadAlongStudioView(store: store) }
                } label: { Label("我的作品", systemImage: "books.vertical.fill").frame(minHeight: 44) }
                NavigationLink {
                    ReadAlongShelf(store: store, editions: editions, favoritesOnly: true) { ReadAlongStudioView(store: store) }
                } label: { Label("最近喜欢", systemImage: "heart.fill").frame(minHeight: 44) }
                ParentAccessLink("本机陪伴记录", systemImage: "clock") { listeningHistory }
                NavigationLink {
                    discoveryScreen(greeting, daily: daily, revision: revision)
                } label: {
                    Label("发现与更多", systemImage: "sparkle.magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            navigationBar(suggestion)
        }
        .foregroundStyle(ink)
        .tint(accent)
    }

    private func header(evening: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Label("小芽伴读", systemImage: "leaf")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(muted)
                Text(evening ? "今晚故事" : "现在听什么")
                    .font(.system(.largeTitle, design: .serif, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            ParentAccessLink("家长", systemImage: "shield", destination: parent)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 4)
                .frame(minWidth: 44, minHeight: 44)
                .buttonStyle(.plain)
                .accessibilityLabel("家长空间")
        }
    }

    private func listeningCard(_ book: LibraryBook, resume: ReadingVisit?, evening: Bool) -> some View {
        let continued = resume?.versionID == book.versionID ? resume : nil
        let source = book.isOriginalReadAlong ? "现有绘本" : "我的作品"
        let action = book.listeningAction(store: store)
        return VStack(alignment: .leading, spacing: 0) {
            hero(book)
            VStack(alignment: .leading, spacing: 6) {
                Text(continued.map { "上次听到第 \($0.page + 1) 页" } ?? (evening ? "睡前推荐 · " : "推荐 · ") + source)
                    .font(.caption.weight(.semibold)).foregroundStyle(muted)
                Text(book.title)
                    .font(.system(.title2, design: .serif, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(book.languageLabel + " · " + action.note)
                    .font(.subheadline).foregroundStyle(muted)
                NavigationLink {
                    LibraryReaderView(store: store, book: book, autoplay: action.play,
                                      bedtimeMinutes: ReadAlongHomePresentation.bedtimeMinutes(evening: evening),
                                      quietBedtime: evening)
                        .environment(\.sproutTheme, evening ? .bedtime : .day)
                } label: {
                    Label(action.title, systemImage: "play.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 5)
                .accessibilityIdentifier("readAlong.primaryListen")
            }
            .padding(14)
        }
        .background(card, in: RoundedRectangle(cornerRadius: 18))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(rule).allowsHitTesting(false) }
    }

    private func hero(_ book: LibraryBook) -> some View {
        Color.clear.aspectRatio(2.5, contentMode: .fit)
            .overlay {
                if book.versionID == ReadAlongHomePresentation.watercolorVersion,
                   let url = Bundle.main.url(forResource: "moonlight-rabbit", withExtension: "jpg",
                                             subdirectory: "ReadAlongMedia/Highlights"),
                   let cover = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: cover).resizable().scaledToFill()
                } else {
                    ReadAlongCover(book: book, profile: store.family?.profileID)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    private func shelf(_ recommendation: UUID?) -> some View {
        ReadAlongShelf(store: store, editions: editions, recommendation: recommendation) {
            ReadAlongStudioView(store: store)
        }
        .environment(\.sproutTheme, .editorial)
    }

    private var listeningHistory: some View {
        let versions = Set(books.map(\.versionID))
        let visits = store.visits.filter {
            $0.profileID == store.family?.profileID && $0.remoteScope == nil && versions.contains($0.versionID)
        }
        let seconds = visits.reduce(0.0) { $0 + $1.activeSeconds }
        return List {
            LabeledContent("累计共读", value: "\(Int(seconds / 60)) 分钟")
            LabeledContent("读完的绘本", value: "\(Set(visits.filter { $0.finishedAt != nil }.map(\.versionID)).count) 本")
            Text("只统计此设备当前档案中仍可访问的绘本，包含看图和听故事的时间。").font(.footnote)
        }.navigationTitle("本机陪伴记录")
    }

    private func sources() -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("编一本特别的绘本，听家人讲故事").font(.headline).accessibilityAddTraits(.isHeader)
            if typeSize.isAccessibilitySize {
                VStack(spacing: 8) { sourceLinks }
            } else {
                HStack(alignment: .top, spacing: 8) { sourceLinks }
            }
        }
    }

    @ViewBuilder private var sourceLinks: some View {
        ParentAccessLink("给孩子编故事", systemImage: "sparkles", iconOnly: true) {
            ReadAlongStudioView(store: store)
        }
        .buttonStyle(ReadAlongSourceActionStyle(title: "给孩子编故事", detail: "AI 故事与插画",
                                               icon: "sparkles", paper: card, outline: rule, muted: muted))
        .accessibilityLabel("给孩子编故事").accessibilityHint("需要家长验证")
        .accessibilityIdentifier("readAlong.createBook")
        ParentAccessLink("用我的声音讲", systemImage: "mic.fill", iconOnly: true) {
            FamilyVoiceView()
        }
        .buttonStyle(ReadAlongSourceActionStyle(title: "用我的声音讲", detail: "录音与试听",
                                               icon: "mic.fill", paper: card, outline: rule, muted: muted))
        .accessibilityLabel("用我的声音讲").accessibilityHint("需要家长验证")
        .accessibilityIdentifier("readAlong.familyVoice")
    }

    private func sourceCard(_ title: String, detail: String, icon: String) -> some View {
        ReadAlongSourceCard(title: title, detail: detail, icon: icon, paper: card, outline: rule, muted: muted)
    }

    private func navigationBar(_ suggestion: UUID?) -> some View {
        HStack(spacing: 8) {
            tab("今晚", icon: "moon.stars").foregroundStyle(accent)
                .accessibilityAddTraits(.isSelected)
            NavigationLink { shelf(suggestion) } label: {
                tab("书架", icon: "book.closed")
            }.buttonStyle(.plain)
            NavigationLink { ReadAlongCreationHub(store: store) } label: {
                tab("创作", icon: "pencil.line")
            }.buttonStyle(.plain)
        }
        .foregroundStyle(muted)
        .padding(.horizontal, 20)
        .padding(.top, 5)
        .background(alignment: .top) {
            paper.ignoresSafeArea(edges: .bottom)
            Rectangle().fill(rule).frame(height: 1).frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func tab(_ title: String, icon: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.body).accessibilityHidden(true)
            Text(title).font(.caption.weight(.semibold))
        }.frame(maxWidth: .infinity, minHeight: 44).accessibilityElement(children: .combine)
    }

    private func discoveryScreen(_ greeting: ReadAlongGreeting, daily: LibraryBook?, revision: UUID?) -> some View {
        let theme = SproutTheme.editorial
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SproutMascot(pose: greeting == .bedtime ? .sleep : .wave, size: 52)
                    Button {
                        let name = store.family?.nickname.nonEmpty ?? "小朋友"
                        SproutFeedback.shared.say(name + "，" + (editorial.greetings[greeting.rawValue] ?? greeting.message),
                                                  theme: theme, allowAtNight: true)
                    } label: {
                        Text(editorial.greetings[greeting.rawValue] ?? greeting.message)
                            .frame(minHeight: 44)
                    }.buttonStyle(.plain)
                    Spacer(minLength: 0)
                }
                NavigationLink {
                    ReadAlongShelf(store: store, editions: editions, favoritesOnly: true) { ReadAlongStudioView(store: store) }
                } label: {
                    HStack {
                        AdventurePortraitBadge(profile: store.family?.profileID, avatar: avatar, size: 38, apron: false)
                            .accessibilityHidden(true)
                        Text("我的书架").font(.subheadline.weight(.semibold))
                    }.frame(minHeight: 44)
                }.buttonStyle(.plain)
                NavigationLink {
                    ReadAlongStars(activity: activity, books: books)
                } label: { shortcut("故事星", icon: "star", theme: theme) }.buttonStyle(.plain)
                if let suggested = books.first(where: { $0.versionID == revision }) {
                    NavigationLink {
                        ReadAlongBedtime(store: store, tonight: tonightBooks, suggestion: suggested)
                    } label: { shortcut("睡前仪式与今晚列表", icon: "moon.stars", theme: theme) }.buttonStyle(.plain)
                }
                ParentAccessLink("排今晚的书", systemImage: "list.bullet", sheetTheme: theme) {
                    ReadAlongTonightEditor(store: store)
                }.frame(minHeight: 44)
                discovery(daily, theme: theme)
            }.padding(16)
        }
        .environment(\.sproutTheme, theme)
        .background(paper.ignoresSafeArea())
        .navigationTitle("发现")
        .toolbar(.visible, for: .navigationBar)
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
        } else {
            activity = .init()
            tonight = []
        }
    }
}

private struct ReadAlongSourceCard: View {
    let title: String
    let detail: String
    let icon: String
    let paper: Color
    let outline: Color
    let muted: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon).font(.subheadline).accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.caption).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
        .background(paper, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(outline).allowsHitTesting(false) }
        .accessibilityElement(children: .combine)
    }
}

private struct ReadAlongSourceActionStyle: ButtonStyle {
    let title: String
    let detail: String
    let icon: String
    let paper: Color
    let outline: Color
    let muted: Color

    func makeBody(configuration: Configuration) -> some View {
        ReadAlongSourceCard(title: title, detail: detail, icon: icon, paper: paper, outline: outline, muted: muted)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

extension LibraryStore {
    var readAlongBooks: [LibraryBook] {
        books.filter { book in
            guard ReadAlongHomePresentation.canAccess(owner: book.cloudOwner, current: FamilyVoiceClient.shared.narrationCacheScope) else { return false }
            return ReadAlongBook.title(book.versionID) != nil ||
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
