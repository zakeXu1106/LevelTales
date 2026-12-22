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
    @State private var outfit = CottageWardrobe()
    @State private var activity = ReadAlongActivity()
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize

    private var books: [LibraryBook] { store.playableReadAlongBooks(signedIn: client.fullCatalogAccess) }
    private var tonightBooks: [LibraryBook] {
        tonight.compactMap { version in books.first { $0.versionID == version } }
    }
    @State private var bannerSelection: UUID?
    @ScaledMetric(relativeTo: .body) private var resumeHeight: CGFloat = 112

    @AppStorage(ReadAlongPlaybackRate.key) private var rate = 1.0

    private let ink = SproutTheme.day.ink
    private let muted = SproutTheme.day.secondary
    private let paper = SproutTheme.day.background
    private let accent = SproutTheme.day.accent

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
            guard ReadAlongBook.shelfVersions.contains(ReadAlongBook.shelfVersion(for: book.versionID)) else { return nil }
            let age: ReadAlongAgeFilter = book.maxAgeMonths < 36 ? .younger : book.minAgeMonths >= 36 ? .older : .all
            return .init(id: book.id, revision: book.versionID, language: .init(locale: book.language), age: age)
        }
        return editorial.choose(from: candidates, age: .init(months: store.ageMonths),
                                history: activity.recentBefore(date), at: date, range: listeningRange)
    }

    private func page(_ greeting: ReadAlongGreeting, evening: Bool, suggestion: UUID?) -> some View {
        let catalog = books
        let accessible = store.historyBooks(signedIn: client.fullCatalogAccess)
        let resume = store.recentListening(in: accessible)
        let familyBook = books.first { item in
            guard !item.isOriginalReadAlong, listeningRange.includes(.init(locale: item.language)) else { return false }
            let preferred = item.preferredNarration(profile: store.family?.profileID)
            if let preferred, preferred != "device" {
                return client.offlineNarration(preferred, book: item.readAlongVoiceBook) != nil
            }
            return item.listeningAudio.available
        }
        let visible = resume.isEmpty ? catalog : accessible
        let order = ReadAlongHomePresentation.bannerOrder(
            visible: visible.map(\.versionID), recent: resume.map(\.versionID),
            tonight: tonight, daily: familyBook?.versionID ?? suggestion, evening: evening)
        let revision = bannerSelection.flatMap { order.contains($0) ? $0 : nil } ?? order.first
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                StoryCreationActions(store: store)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(resume.isEmpty ? (evening ? "睡前推荐" : "小芽推荐") : "最近收听")
                            .font(SproutTheme.bookTitle).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if !resume.isEmpty {
                            ParentAccessLink("全部记录", systemImage: "clock") { ReadAlongListeningHistory(store: store) }
                                .font(.footnote.bold()).foregroundStyle(accent).frame(minHeight: 44)
                                .accessibilityHint("需要家长验证")
                        }
                    }
                    if let featured = visible.first(where: { $0.versionID == revision }) {
                        listeningCard(featured, order: order, visible: visible, visits: resume, evening: evening)
                            .onChange(of: order.first) { bannerSelection = nil }
                            .onChange(of: store.family?.profileID) { bannerSelection = nil }
                    } else {
                        Text("还没有可听的绘本。").foregroundStyle(muted)
                    }
                }
                NavigationLink { shelf(suggestion, greeting: greeting, revision: revision) } label: {
                    StoryGardenLink(books: books.filter { $0.isOriginalReadAlong },
                                    trial: !client.fullCatalogAccess)
                }.buttonStyle(.plain).accessibilityIdentifier("readAlong.existingBooks")
                if let profile = store.family?.profileID {
                    NavigationLink { ReadAlongStars(profile: profile, store: store, books: books) } label: {
                        HStack {
                            CottageAvatar(outfit: outfit).frame(width: 60, height: 60)
                            VStack(alignment: .leading) {
                                Text("我的故事小屋").font(.headline)
                                if let day = activity.lastSurprise, day < Calendar.current.startOfDay(for: Date()) {
                                    Text("昨晚的星星来啦").font(.caption)
                                } else { Text("换装 · 伙伴 · 纪念册").font(.caption) }
                            }
                            Spacer()
                            Label(String(activity.starCount), systemImage: "star.fill")
                            Image(systemName: "chevron.right")
                        }.padding(.horizontal, 14).padding(.vertical, 8).background(SproutTheme.day.sky, in: RoundedRectangle(cornerRadius: 22))
                    }.buttonStyle(.plain)
                }
                HStack(spacing: 12) {
                    NavigationLink {
                        ReadAlongShelf(store: store, editions: editions, creationsOnly: true) { ReadAlongStudioView(store: store) }
                    } label: {
                        Label("我的绘本", systemImage: "book.closed.fill").frame(maxWidth: .infinity, minHeight: 48)
                            .background(SproutTheme.day.sky, in: Capsule())
                    }
                    NavigationLink {
                        ReadAlongShelf(store: store, editions: editions, favoritesOnly: true) { ReadAlongStudioView(store: store) }
                    } label: {
                        Label("我的收藏", systemImage: "heart.fill").frame(maxWidth: .infinity, minHeight: 48)
                            .background(SproutTheme.hex(0xFFE4DE), in: Capsule())
                    }
                }.buttonStyle(.plain).font(.subheadline.bold())
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .safeAreaInset(edge: .top, spacing: 0) {
            header(evening: evening)
                .padding(.horizontal, 20).padding(.vertical, 8)
                .frame(maxWidth: 620).frame(maxWidth: .infinity)
                .background(paper)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            navigationBar(suggestion, greeting: greeting, revision: revision)
        }
        .foregroundStyle(ink)
        .tint(accent)
    }

    private func header(evening: Bool) -> some View {
        HStack(spacing: 10) {
            if let profile = store.family?.profileID {
                NavigationLink { ReadAlongStars(profile: profile, store: store, books: books) } label: {
                    CottagePortrait(portrait: outfit.portrait, size: 50, hat: outfit.chosen("帽子"))
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "tshirt.fill").font(.caption2).foregroundStyle(.white)
                                .padding(4).background(accent, in: Circle())
                        }
                }.buttonStyle(.plain).accessibilityLabel("我的故事小屋")
            } else { SproutMascot(pose: evening ? .sleep : .wave, size: 62) }
            VStack(alignment: .leading, spacing: 3) {
                Text("小芽伴读").font(SproutTheme.meta).foregroundStyle(accent)
                Text(evening ? "晚安，小主角" : "你好，小主角")
                    .font(.system(.title2, design: .rounded, weight: .heavy))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            ParentAccessLink("家长", systemImage: "shield.fill", destination: parent)
                .font(.subheadline.bold()).buttonStyle(.plain)
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(SproutTheme.day.mint, in: Capsule())
                .accessibilityLabel("家长空间")
        }
    }

    private func progressLine(_ book: LibraryBook, visit: ReadingVisit, edition: String?) -> some View {
        let timings: [Double]?
        if let edition, edition != "device" {
            timings = ReadAlongDuration.pageDurations(book, edition: edition)
        } else {
            timings = book.routedVoice(months: store.ageMonths).audio.timings
        }
        let speed = ReadAlongPlaybackRate.allowed(rate)
        let remaining = timings.flatMap {
            ReadAlongTimeline.remaining(durations: $0, page: visit.page, position: visit.position, speed: speed)
        }
        let total = (timings?.reduce(0, +) ?? 0) / speed
        let fallback = Double(visit.page) / Double(max(1, book.pages.count))
        let fraction = remaining.map { 1 - Double($0) / max(total, 1) } ?? fallback
        return HStack(spacing: 6) {
            ProgressView(value: min(1, max(0, fraction))).tint(accent)
            if let remaining, !typeSize.isAccessibilitySize {
                Text(Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond)))
                    .font(.caption2.monospacedDigit()).foregroundStyle(muted)
                    .accessibilityLabel("剩余时间")
            }
        }
    }

    private func listeningCard(_ book: LibraryBook, order: [UUID], visible: [LibraryBook],
                               visits: [ReadingVisit], evening: Bool) -> some View {
        let selection = Binding<UUID>(get: { book.versionID }, set: { bannerSelection = $0 })
        return VStack(spacing: 6) {
            TabView(selection: selection) {
                ForEach(order, id: \.self) { id in
                    if let item = visible.first(where: { $0.versionID == id }) {
                        resumeRow(item, visits: visits, evening: evening).tag(id)
                    }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: typeSize.isAccessibilitySize ? resumeHeight * 2.1 : resumeHeight)
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .modifier(SproutCard(radius: 22))
            .accessibilityIdentifier("readAlong.storyBanner")
            if order.count > 1 {
                HStack(spacing: 5) {
                    ForEach(order, id: \.self) { id in
                        Capsule().fill(accent.opacity(id == book.versionID ? 1 : 0.22))
                            .frame(width: id == book.versionID ? 16 : 6, height: 5)
                    }
                }.accessibilityHidden(true)
            }
        }
    }

    private func resumeRow(_ book: LibraryBook, visits: [ReadingVisit], evening: Bool) -> some View {
        let visit = visits.first { $0.versionID == book.versionID }
        let replay = visit?.finishedAt != nil
        let edition = visit?.heardEdition ?? visit?.narrationEdition
        let action = book.listeningAction(store: store, explicit: edition)
        let canReplay = replay && action.play && (edition == nil || edition == "device" ||
            edition.flatMap { client.offlineNarration($0, book: book.readAlongVoiceBook) } != nil)
        let title = canReplay ? "再听一次" : action.title
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            NavigationLink {
                ReadAlongBookDetails(store: store, book: book)
            } label: {
                HStack(spacing: 12) {
                    if typeSize < .xxLarge {
                        ReadAlongCover(book: book, profile: store.family?.profileID, ratio: 1.05,
                                       bannerPage: visit?.page ?? 0)
                            .frame(width: 78).clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(book.versionID == ReadAlongBook.trialVersion ? "龟兔赛跑 · 快速版" : book.title)
                            .font(SproutTheme.bookTitle).lineLimit(2)
                        Text(resumeCaption(book, visit: visit, note: action.note))
                            .font(.caption).foregroundStyle(muted).lineLimit(2)
                        if let visit, !replay { progressLine(book, visit: visit, edition: edition) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("查看绘本详情")
            NavigationLink {
                LibraryReaderView(store: store, book: book, autoplay: action.play, initialEdition: edition,
                                  bedtimeMinutes: ReadAlongHomePresentation.bedtimeMinutes(evening: evening),
                                  quietBedtime: evening, restartStory: replay)
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: action.play ? (canReplay ? "arrow.counterclockwise" : "play.fill") : "headphones")
                        .font(.headline).foregroundStyle(ink)
                        .frame(width: 46, height: 46).background(SproutTheme.day.homeAction, in: Circle())
                    if !typeSize.isAccessibilitySize {
                        Text(action.play ? (canReplay ? "重听" : (visit == nil ? "开始听" : "继续听")) : "选旁白")
                            .font(.caption2.bold()).foregroundStyle(ink).fixedSize()
                    }
                }
            }.buttonStyle(.plain).accessibilityLabel(title + "，" + book.title)
                .accessibilityIdentifier("readAlong.primaryListen")
        }.padding(.horizontal, 12)
    }

    private func resumeCaption(_ book: LibraryBook, visit: ReadingVisit?, note: String) -> String {
        guard let visit else { return book.languageLabel + " · " + note }
        let position = visit.finishedAt == nil ? "第 \(visit.page + 1)/\(book.pages.count) 页" : "已听完"
        return position + " · " + note
    }

    private func shelf(_ recommendation: UUID?, greeting: ReadAlongGreeting, revision: UUID?) -> some View {
        ReadAlongShelf(store: store, editions: editions, recommendation: recommendation) {
            ReadAlongStudioView(store: store)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink("发现更多") {
                    discoveryScreen(greeting, revision: revision)
                }
            }
        }
    }

    private func navigationBar(_ suggestion: UUID?, greeting: ReadAlongGreeting, revision: UUID?) -> some View {
        HStack(spacing: 8) {
            tab("首页", icon: "house.fill").foregroundStyle(accent)
                .background(SproutTheme.day.mint, in: Capsule())
                .accessibilityAddTraits(.isSelected)
            NavigationLink { shelf(suggestion, greeting: greeting, revision: revision) } label: {
                tab("书架", icon: "book.closed.fill")
            }.buttonStyle(.plain)
            NavigationLink { ReadAlongCreationHub(store: store) } label: {
                tab("创作", icon: "paintpalette.fill")
            }.buttonStyle(.plain)
        }
        .foregroundStyle(muted)
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .background(SproutTheme.day.card.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Divider() }
    }

    private func tab(_ title: String, icon: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.body).accessibilityHidden(true)
            Text(title).font(.caption.weight(.semibold))
        }.frame(maxWidth: .infinity, minHeight: 44).accessibilityElement(children: .combine)
    }

    private func discoveryScreen(_ greeting: ReadAlongGreeting, revision: UUID?) -> some View {
        let theme = SproutTheme.day
        let pick = recommendation(on: Date())
        let daily = books.first { $0.versionID == pick }
        let suggested = tonightBooks.first ?? books.first { $0.versionID == revision } ?? daily ?? books.first
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    SproutMascot(pose: greeting == .bedtime ? .sleep : .wave, size: 48)
                    Button {
                        let name = store.family?.nickname.nonEmpty ?? "小朋友"
                        SproutFeedback.shared.say(name + "，" + (editorial.greetings[greeting.rawValue] ?? greeting.message),
                                                  theme: theme, allowAtNight: true)
                    } label: {
                        Label(editorial.greetings[greeting.rawValue] ?? greeting.message, systemImage: "speaker.wave.2.fill")
                            .font(.subheadline.bold()).multilineTextAlignment(.leading).frame(minHeight: 44)
                    }
                }
                dailySection(daily)
                if let suggested {
                    VStack(spacing: 0) {
                        NavigationLink {
                            ReadAlongBedtime(store: store, tonight: tonightBooks, suggestion: suggested)
                        } label: {
                            HStack {
                                Image(systemName: "moon.stars.fill").font(.title2)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("今晚听什么").font(.headline)
                                    Text(tonightBooks.isEmpty ? "睡前推荐 · " + suggested.title : "今晚列表 · " + String(tonightBooks.count) + " 本")
                                        .font(.subheadline).foregroundStyle(muted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                            }.padding(16).contentShape(Rectangle())
                        }
                        Divider()
                        ParentAccessLink("家长安排今晚列表", systemImage: "list.bullet", sheetTheme: theme) {
                            ReadAlongTonightEditor(store: store)
                        }.frame(minHeight: 48)
                    }.background(theme.lavender, in: RoundedRectangle(cornerRadius: 22))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 142))], spacing: 12) {
                    NavigationLink {
                        ReadAlongShelf(store: store, editions: editions, favoritesOnly: true) { ReadAlongStudioView(store: store) }
                    } label: {
                        Label("我的收藏", systemImage: "heart.fill").frame(maxWidth: .infinity, minHeight: 76)
                            .background(theme.cream, in: RoundedRectangle(cornerRadius: 20))
                    }
                    if let profile = store.family?.profileID {
                        NavigationLink { ReadAlongStars(profile: profile, store: store, books: books) } label: {
                            HStack(spacing: 2) {
                                CottageAvatar(outfit: outfit).frame(width: 52, height: 58)
                                Text("故事小屋")
                            }.frame(maxWidth: .infinity, minHeight: 76)
                                .background(theme.mint, in: RoundedRectangle(cornerRadius: 20))
                        }
                    }
                }.font(.subheadline.bold())
            }.buttonStyle(.plain).foregroundStyle(ink).padding(18)
                .frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
        .environment(\.sproutTheme, theme)
        .background(paper.ignoresSafeArea())
        .navigationTitle("发现")
        .toolbar(.visible, for: .navigationBar)
    }

    private func dailySection(_ daily: LibraryBook?) -> some View {
        let pool = listeningRange.pool(books) { .init(locale: $0.language) }
        return VStack(alignment: .leading, spacing: 12) {
            Picker("推荐和随机听的语言", selection: $listeningRange) {
                ForEach(ReadAlongLanguageRange.allCases) { option in Text(option.title).tag(option) }
            }.pickerStyle(.segmented)
            if let daily {
                NavigationLink {
                    ReadAlongBookDetails(store: store, book: daily)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        ReadAlongCover(book: daily, profile: store.family?.profileID, ratio: 2, bannerPage: 0)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                        Label("每日一本", systemImage: "sun.max.fill").font(.caption.bold()).foregroundStyle(accent)
                        HStack {
                            Text(daily.title).font(SproutTheme.heading).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                    }.contentShape(Rectangle())
                }
            } else { Text(pool.isEmpty ? "这个语言暂时没有绘本，换个语言试试。" : "今天还没有新推荐，试试随机听。") }
            if !pool.isEmpty {
                Button {
                    randomBook = pool.randomElement()?.versionID
                } label: {
                    Label("随机听一本", systemImage: "shuffle").font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(SproutTheme.day.homeAction, in: Capsule())
                }
            }
        }.padding(14).modifier(SproutCard())
    }

    private func refreshTonight() {
        if let profile = store.family?.profileID {
            let preferences = ReadAlongLocalPreferences(profile: profile)
            activity = preferences.activity
            outfit = preferences.outfit
            let next = preferences.tonight
            if next != tonight { tonight = next }
        } else {
            activity = .init()
            tonight = []
        }
    }
}

private struct StoryGardenLink: View {
    let books: [LibraryBook]
    let trial: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var covers: [LibraryBook] {
        var seen = Set<String>()
        return Array(books.filter { book in
            guard let art = ReadAlongBook.title(book.versionID)?.pages.first?.art else { return false }
            return seen.insert(art).inserted
        }.prefix(3))
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("故事乐园").font(SproutTheme.bookTitle)
                Text(trial ? "中英文经典绘本 · 试听 3 本" : "精选中英文经典绘本")
                    .font(SproutTheme.meta).foregroundStyle(SproutTheme.day.secondary)
            }
            Spacer(minLength: 0)
            if typeSize < .xxLarge {
                HStack(spacing: -21) {
                    ForEach(Array(covers.enumerated()), id: \.element.versionID) { index, book in
                        ReadAlongCover(book: book, profile: nil, ratio: 4.0 / 3.0)
                            .frame(width: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .padding(2).background(.white, in: RoundedRectangle(cornerRadius: 8))
                            .shadow(color: .black.opacity(0.13), radius: 2, y: 2)
                            .rotationEffect(.degrees(Double(index - 1) * 10))
                            .offset(y: index == 1 ? -4 : 2)
                            .zIndex(index == 1 ? 1 : 0)
                    }
                }.accessibilityHidden(true)
            }
            Image(systemName: "chevron.right").font(.subheadline.bold()).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 18)
        .background(SproutTheme.day.cream, in: RoundedRectangle(cornerRadius: 22))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct StoryDestination: View {
    let title: String
    let note: String
    let symbol: String
    let color: Color
    let surface: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(color)
                .frame(width: 48, height: 48).background(.white.opacity(0.85), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(SproutTheme.bookTitle)
                Text(note).font(SproutTheme.meta).foregroundStyle(SproutTheme.day.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.subheadline.bold()).accessibilityHidden(true)
        }
        .foregroundStyle(SproutTheme.day.ink)
        .padding(14)
        .background(surface, in: RoundedRectangle(cornerRadius: 22))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct StoryCreationActions: View {
    @ObservedObject var store: LibraryStore
    @Environment(\.dynamicTypeSize) private var typeSize
    var expanded = false

    var body: some View {
        let stacked = expanded || typeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            ParentAccessLink(StoryHomeAction.create.title, systemImage: "paintbrush.fill", iconOnly: true) {
                ReadAlongStudioView(store: store)
            }
            .buttonStyle(StoryActionStyle(action: .create, wide: stacked))
            .accessibilityLabel(StoryHomeAction.create.spokenLabel(preview: ProductScope.current.localPreview))
            .accessibilityHint("需要家长验证")
            .accessibilityIdentifier("readAlong.createBook")
            ParentAccessLink(StoryHomeAction.family.title, systemImage: "mic.fill", iconOnly: true) {
                FamilyVoiceView()
            }
            .buttonStyle(StoryActionStyle(action: .family, wide: stacked))
            .accessibilityLabel(StoryHomeAction.family.spokenLabel(preview: ProductScope.current.localPreview))
            .accessibilityHint("需要家长验证")
            .accessibilityIdentifier("readAlong.familyVoice")
        }
    }
}

private struct StoryActionStyle: ButtonStyle {
    let action: StoryHomeAction
    let wide: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    private var story: Bool { action == .create }
    private var color: Color { SproutTheme.hex(story ? 0x63419E : 0x17644F) }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let row = wide && !typeSize.isAccessibilitySize
        let layout = row ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 10))
        let surface = story ? SproutTheme.day.lavender : SproutTheme.day.mint
        return layout {
            VStack(alignment: .leading, spacing: 5) {
                Text(action.title).font(.system(.title3, design: .rounded, weight: .heavy))
                    .minimumScaleFactor(0.85)
                Text(action.subtitle(preview: ProductScope.current.localPreview)).font(SproutTheme.meta)
                    .minimumScaleFactor(0.85)
            }
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            ZStack {
                Circle().fill(.white.opacity(0.55)).frame(width: 84, height: 84)
                SproutMascot(pose: story ? .paint : .moon, size: 96)
            }.accessibilityHidden(true)
            HStack(spacing: 5) {
                Label(action.badge, systemImage: story ? "sparkles" : "waveform")
                    .font(.caption.bold()).fixedSize(horizontal: false, vertical: true)
                if !row { Spacer(minLength: 0) }
                Image(systemName: "arrow.right").font(.caption.bold())
            }
        }
        .padding(.vertical, 14).padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .foregroundStyle(color)
        .background(LinearGradient(colors: [.white.opacity(0.32), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
        .background(surface).clipShape(shape)
        .overlay(shape.strokeBorder(color.opacity(0.08)))
        .scaleEffect(configuration.isPressed ? 0.98 : 1)
        .opacity(configuration.isPressed ? 0.82 : 1)
        .contentShape(shape)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

struct ReadAlongListeningHistory: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var client = FamilyVoiceClient.shared

    var body: some View {
        let books = store.historyBooks(signedIn: client.fullCatalogAccess)
        let history = store.recentListening(in: books)
        let versions = Set(books.map(\.versionID))
        let visits = store.visits.filter {
            $0.profileID == store.family?.profileID && $0.remoteScope == nil && versions.contains($0.versionID)
        }
        let seconds = visits.reduce(0.0) { $0 + $1.activeSeconds }
        return List {
            Section("本机陪伴记录") {
                LabeledContent("累计共读（含看图）", value: "\(Int(seconds / 60)) 分钟")
                LabeledContent("读完的绘本", value: "\(Set(visits.filter { $0.finishedAt != nil }.map(\.versionID)).count) 本")
            }
            Section("全部收听记录") {
                if history.isEmpty { Text("还没有收听记录") }
                ForEach(history, id: \.id) { visit in
                    if let book = books.first(where: { $0.versionID == visit.versionID }) {
                        NavigationLink {
                            ReadAlongBookDetails(store: store, book: book)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(book.versionID == ReadAlongBook.trialVersion ? "龟兔赛跑 · 快速版" : book.title)
                                Text((visit.lastHeardAt ?? visit.updatedAt).formatted(date: .abbreviated, time: .shortened)
                                     + (visit.finishedAt == nil ? " · 第 \(visit.page + 1) 页" : " · 已听完"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }.storyFormStyle().navigationTitle("陪伴记录")
    }
}

extension LibraryStore {
    func historyBooks(signedIn: Bool) -> [LibraryBook] {
        var items = playableReadAlongBooks(signedIn: signedIn)
        if let quick = raceBook(fullLength: false, signedIn: signedIn),
           !items.contains(where: { $0.versionID == quick.versionID }) { items.append(quick) }
        return items
    }

    func recentListening(in available: [LibraryBook]) -> [ReadingVisit] {
        guard let profile = family?.profileID else { return [] }
        let versions = Set(available.map(\.versionID))
        let coverage = ReadAlongLocalPreferences(profile: profile).activity.coverage
        return visits.filter { visit in
            guard visit.profileID == profile, visit.remoteScope == nil,
                  versions.contains(visit.versionID) else { return false }
            // Old visits tracked screen time. Require audio coverage before using that estimate.
            if visit.listeningSeconds == nil {
                guard coverage[visit.versionID] != nil else { return false }
                return visit.activeSeconds >= 10 || visit.finishedAt != nil
            }
            return ReadAlongHomePresentation.qualifies(seconds: visit.listeningSeconds ?? 0,
                completedPage: visit.heardWholePage == true, finishedAudio: visit.audioFinished == true)
        }.sorted { ($0.lastHeardAt ?? $0.updatedAt) > ($1.lastHeardAt ?? $1.updatedAt) }
    }

    var readAlongBooks: [LibraryBook] {
        books.filter { book in
            guard ReadAlongHomePresentation.canAccess(owner: book.cloudOwner, current: FamilyVoiceClient.shared.narrationCacheScope) else { return false }
            if book.isOriginalReadAlong {
                return ReadAlongBook.shelfVersions.contains(book.versionID)
            }
            return book.shelvedAt != nil && !LibraryTemplate.adventures.contains { $0.versionID == book.versionID }
        }
    }

    // Browsing defaults to the full story. Each length keeps its own progress.
    func raceBook(fullLength: Bool, signedIn: Bool) -> LibraryBook? {
        guard let version = fullLength ? ReadAlongBook.fullRaceVersion : ReadAlongBook.trialVersion,
              ReadAlongCatalogAccess.permits(version, bundled: true, signedIn: signedIn) else { return nil }
        return books.first { $0.versionID == version && $0.cloudOwner == nil }
    }

    func playableReadAlongBooks(signedIn: Bool) -> [LibraryBook] {
        return readAlongBooks.map { book in
            guard book.versionID == ReadAlongBook.trialVersion,
                  let full = raceBook(fullLength: true, signedIn: signedIn) else { return book }
            return full
        }.filter {
            ReadAlongCatalogAccess.permits($0.versionID, bundled: $0.isOriginalReadAlong, signedIn: signedIn)
        }
    }

}

struct ReadAlongCover: View {
    let book: LibraryBook
    let profile: UUID?
    var ratio: CGFloat = 1.6
    var bannerPage: Int? = nil

    var body: some View {
        Color.clear.aspectRatio(ratio, contentMode: .fit)
            .overlay {
                if let image = coverImage {
                    if bannerPage == nil, let entry = ReadAlongBook.title(book.versionID), entry.reader != nil || entry.cover != nil {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity).background(.white)
                    } else {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                } else {
                    StoryPageArtwork(profileID: profile, bookID: book.id, versionID: book.versionID, page: bannerPage ?? 0,
                                     fallbackStyle: book.art)
                }
            }
            .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }

    private var coverImage: UIImage? {
        if let page = bannerPage, book.pages.indices.contains(page) {
            if let entry = ReadAlongBook.title(book.versionID), entry.pages.indices.contains(page),
               let url = ReadAlongBook.media(entry.pages[page].art),
               let image = UIImage(contentsOfFile: url.path) { return image }
            if let profile, let image = StoryIllustrationStore.readAlongImage(page: page + 1,
                in: .init(profile: profile, book: book.id, version: book.versionID)) { return image }
        }
        if book.versionID == ReadAlongHomePresentation.watercolorVersion,
           let url = Bundle.main.url(forResource: "moonlight-rabbit", withExtension: "jpg", subdirectory: "ReadAlongMedia/Highlights"),
           let image = UIImage(contentsOfFile: url.path) { return image }
        if let url = ReadAlongBook.title(book.versionID)?.coverURL { return UIImage(contentsOfFile: url.path) }
        if let profile {
            return StoryIllustrationStore.readAlongImage(page: 1,
                in: .init(profile: profile, book: book.id, version: book.versionID))
        }
        return nil
    }
}

struct ReadAlongCreationHub: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var client = FamilyVoiceClient.shared
    @StateObject private var editions = ReadAlongEditions()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    SproutMascot(pose: .cheer, size: 70)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("今天想做什么？").font(SproutTheme.heading)
                        Text("和家人一起，做一本会说话的书。").font(SproutTheme.meta)
                            .foregroundStyle(SproutTheme.day.secondary)
                    }
                }
                StoryCreationActions(store: store, expanded: true)
                Text("我的创作").font(SproutTheme.heading).padding(.top, 8).accessibilityAddTraits(.isHeader)
                NavigationLink {
                    ReadAlongShelf(store: store, editions: editions, creationsOnly: true) { ReadAlongStudioView(store: store) }
                } label: {
                    StoryDestination(title: "我的绘本", note: ProductScope.current.localPreview ? "查看本机体验作品" : "看绘本、找回作品或继续创作", symbol: "books.vertical.fill",
                                     color: .orange, surface: SproutTheme.day.cream)
                }.buttonStyle(.plain)
                ParentAccessLink("声音管理", systemImage: "waveform", featureDetail: ProductScope.current.localPreview ? "管理本机示例音色" : "试听和管理已授权的声音") {
                    FamilyVoiceView()
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16).padding(.vertical, 7)
                .background(SproutTheme.day.sky, in: RoundedRectangle(cornerRadius: 22))
            }.padding(18).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
        .foregroundStyle(SproutTheme.day.ink)
        .background(SproutTheme.day.background.ignoresSafeArea())
        .navigationTitle("创作小屋")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: client.editionChange) {
            await editions.reload(store.playableReadAlongBooks(signedIn: client.fullCatalogAccess), client: client)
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
                ForEach(store.playableReadAlongBooks(signedIn: client.fullCatalogAccess), id: \.versionID) { book in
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
                                Text("\(book.languageLabel) · " + ReadAlongDuration.label(book, profile: store.family?.profileID, months: store.ageMonths))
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
