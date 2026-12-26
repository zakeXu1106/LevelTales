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
    private var homeBooks: [LibraryBook] { books.filter { !$0.title.hasSuffix(" · 体验版") } }
    private var tonightBooks: [LibraryBook] {
        tonight.compactMap { version in homeBooks.first { $0.versionID == version } }
    }
    private let featuredSamples = CottageSample.collection.filter { $0.lines.count == 16 }
    @State private var selectedSampleID = "trip"
    @State private var familyProgress = [String: FamilyBookmark]()
    @State private var moonBook: CottageSample?
    @State private var parentingTopic: CottageSample?
    @State private var activeSample: CottageSample?
    @State private var creationTopic: String?
    @State private var pendingCreationTopic: String?
    @ScaledMetric(relativeTo: .body) private var bannerHeight: CGFloat = 248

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
        .navigationDestination(item: $creationTopic) { topic in
            ReadAlongCreationHub(store: store, suggestedTopic: topic)
        }
        .sheet(item: $activeSample, onDismiss: {
            refreshTonight()
            if let pending = pendingCreationTopic {
                pendingCreationTopic = nil
                creationTopic = pending
            }
        }) { sample in
            SampleReader(book: sample, store: store, onCreateSameTopic: sample.id == "moon-letter" ? nil : { topic in
                pendingCreationTopic = topic
                activeSample = nil
            })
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

    private var createdBookCount: Int {
        books.filter { $0.source.hasPrefix("本机家庭创作") && $0.shelvedAt != nil }.count
    }

    private var favoriteBookCount: Int {
        books.filter { $0.shelvedAt != nil }.count
    }

    private var resumeEntry: (book: LibraryBook, visit: ReadingVisit)? {
        let available = homeBooks
        let unfinished = store.recentListening(in: available).filter { $0.finishedAt == nil }
        guard let visit = unfinished.first,
              let book = available.first(where: { $0.versionID == visit.versionID }) else {
            return nil
        }
        return (book, visit)
    }

    private func bedtimeSuggestion(for suggestion: UUID?) -> LibraryBook? {
        tonightBooks.first
            ?? homeBooks.first { $0.versionID == suggestion }
            ?? homeBooks.first { ReadAlongTopic(category: $0.category) == .bedtime }
            ?? homeBooks.first
    }

    private func page(_ greeting: ReadAlongGreeting, evening: Bool, suggestion: UUID?) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 22) {
                if !featuredSamples.isEmpty {
                    featuredStoryBanner
                }
                aiCreationSection
                contextualSection(evening: evening, suggestion: suggestion)
                familyTopics
                exploreSection(greeting: greeting, suggestion: suggestion)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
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
            navigationBar(suggestion, greeting: greeting, revision: suggestion)
        }
        .foregroundStyle(ink)
        .tint(accent)
    }

    @ViewBuilder
    private func contextualSection(evening: Bool, suggestion: UUID?) -> some View {
        let resume = resumeEntry
        let bedtimeBook = evening ? bedtimeSuggestion(for: suggestion) : nil
        let familyRead = latestFamilyRead
        if resume != nil || bedtimeBook != nil || familyRead != nil {
            VStack(alignment: .leading, spacing: 10) {
                if let (book, mark) = familyRead, mark.updated >= (resume?.visit.lastHeardAt ?? .distantPast) {
                    Button { activeSample = book } label: {
                        HStack {
                            Image(systemName: "play.circle.fill").font(.title2)
                            Text("继续读 · " + book.title).font(.subheadline.bold())
                            Spacer()
                            Text("第 \(mark.page + 1) 页").font(.caption)
                        }.padding(12).modifier(SproutCard())
                    }.buttonStyle(.plain)
                } else if let resume {
                    continueListeningCard(book: resume.book, visit: resume.visit)
                }
                if let bedtimeBook {
                    bedtimeShortcutCard(suggestion: bedtimeBook)
                }
            }
        }
    }

    private var familyTopics: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("今天，宝贝遇到了什么？")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                ForEach(featuredSamples) { item in
                    Button {
                        parentingTopic = item
                    } label: {
                        Text(item.topic).font(.subheadline.bold())
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .padding(.horizontal, 4)
                            .background(parentingTopic?.id == item.id ? SproutTheme.day.mint : Color.white, in: RoundedRectangle(cornerRadius: 16))
                    }.buttonStyle(.plain)
                }
            }
            if let topic = parentingTopic {
                VStack(alignment: .leading, spacing: 8) {
                    Text(topic.title).font(.headline)
                    HStack {
                        Button { activeSample = topic } label: {
                            Label("听精选故事", systemImage: "headphones")
                        }
                        Spacer()
                        Button("为宝贝定制") { creationTopic = topic.id }
                    }.font(.subheadline.bold()).frame(minHeight: 44)
                }.padding(12).modifier(SproutCard())
            }
        }
    }

    private var latestFamilyRead: (CottageSample, FamilyBookmark)? {
        let all = featuredSamples + [moonBook].compactMap { $0 }
        let candidates: [(CottageSample, FamilyBookmark)] = all.compactMap { book in
            guard let mark = familyProgress[book.id], !mark.complete, book.lines.indices.contains(mark.page) else { return nil }
            return (book, mark)
        }
        return candidates.max { $0.1.updated < $1.1.updated }
    }

    private func continueListeningCard(book: LibraryBook, visit: ReadingVisit) -> some View {
        let displayTitle = book.versionID == ReadAlongBook.trialVersion ? "龟兔赛跑 · 快速版" : book.title
        let totalPages = max(book.pages.count, 1)
        let currentPage = min(max(visit.page + 1, 1), totalPages)
        let action = book.listeningAction(store: store, items: editions.byBook[book.versionID, default: []])
        let rowLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return NavigationLink {
            LibraryReaderView(store: store, book: book, autoplay: action.play)
        } label: {
            rowLayout {
                HStack(spacing: 12) {
                    ReadAlongCover(book: book, profile: store.family?.profileID, ratio: 4.0 / 3.0)
                        .frame(width: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("继续收听 · 《\(displayTitle)》")
                            .font(.subheadline.bold())
                            .foregroundStyle(ink)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        HStack(spacing: 8) {
                            Text("第 \(currentPage) / \(totalPages) 页")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(muted)
                                .fixedSize()
                            ProgressView(value: Double(currentPage), total: Double(totalPages))
                                .tint(accent)
                                .frame(maxWidth: 88)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Label(action.play ? "继续听" : action.title, systemImage: action.play ? "play.fill" : "headphones")
                    .font(.caption.bold())
                    .foregroundStyle(ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(SproutTheme.day.homeAction, in: Capsule())
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .modifier(SproutCard(radius: 20))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("继续收听，\(displayTitle)，第 \(currentPage) 页，共 \(totalPages) 页")
        .accessibilityIdentifier("readAlong.continueListening")
    }

    private func bedtimeShortcutCard(suggestion: LibraryBook) -> some View {
        let night = SproutTheme.bedtime
        let subtitle = tonightBooks.isEmpty
            ? "护眼定时哄睡 · 推荐《\(suggestion.title)》"
            : "护眼定时哄睡 · 今晚列表 \(tonightBooks.count) 本"
        return NavigationLink {
            ReadAlongBedtime(store: store, tonight: tonightBooks, suggestion: suggestion)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "moon.stars.fill")
                    .font(.title3)
                    .foregroundStyle(night.accent)
                    .frame(width: 42, height: 42)
                    .background(night.accent.opacity(0.18), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("今晚睡前听书")
                        .font(SproutTheme.bookTitle)
                        .foregroundStyle(night.ink)
                    Text(subtitle)
                        .font(SproutTheme.meta)
                        .foregroundStyle(night.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundStyle(night.accent)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(
                LinearGradient(colors: [night.background, night.card], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(night.accent.opacity(0.28))
            )
            .shadow(color: night.background.opacity(0.22), radius: 8, y: 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("今晚睡前听书，\(subtitle)")
        .accessibilityIdentifier("readAlong.bedtimeShortcut")
    }

    private func sectionHeader(_ title: String, subtitle: String? = nil, badge: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(SproutTheme.bookTitle)
                    .foregroundStyle(ink)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(SproutTheme.meta)
                        .foregroundStyle(muted)
                }
            }
            Spacer(minLength: 8)
            if let badge {
                Text(badge)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(muted)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(SproutTheme.day.secondarySurface, in: Capsule())
                    .accessibilityHidden(true)
            }
        }
    }

    private var aiCreationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("AI 专属定制", subtitle: "把宝贝和爸妈的声音放进绘本")
            StoryCreationActions(store: store)
            if let profile = store.family?.profileID {
                if let moonBook {
                    Button { activeSample = moonBook } label: {
                        Label("读我的专属故事 · " + moonBook.title, systemImage: "moon.stars.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 46)
                    }.buttonStyle(.plain)
                }
                ParentAccessLink(moonBook == nil ? "做一本《月亮口袋》" : "管理月亮口袋和晚安留言",
                                 systemImage: "envelope.fill", readAlongTone: .honey) {
                    MoonLetterSetup(store: store, profile: profile)
                }
            }
            NavigationLink {
                ReadAlongShelf(store: store, editions: editions, creationsOnly: true) { ReadAlongStudioView(store: store) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.title3)
                        .foregroundStyle(SproutTheme.hex(0x63419E))
                        .frame(width: 42, height: 42)
                        .background(SproutTheme.day.lavender, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("我的 AI 绘本")
                            .font(SproutTheme.bookTitle)
                            .foregroundStyle(ink)
                        Text(createdBookCount > 0 ? "已创作 \(createdBookCount) 本家庭专属绘本" : "查看或管理已创作的专属绘本")
                            .font(SproutTheme.meta)
                            .foregroundStyle(muted)
                    }
                    Spacer(minLength: 4)
                    if createdBookCount > 0 {
                        Text("\(createdBookCount) 本")
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(SproutTheme.hex(0x63419E))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(SproutTheme.day.lavender, in: Capsule())
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .foregroundStyle(muted)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(SproutCard(radius: 20))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
        }
    }

    private func exploreSection(greeting: ReadAlongGreeting, suggestion: UUID?) -> some View {
        let secondaryLayout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader("探索与陪伴", subtitle: "内置精选绘本与小主角成长空间")
            NavigationLink { shelf(suggestion, greeting: greeting, revision: suggestion) } label: {
                StoryGardenLink(books: books.filter { $0.isOriginalReadAlong },
                                trial: !client.fullCatalogAccess)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("readAlong.existingBooks")
            secondaryLayout {
                if let profile = store.family?.profileID {
                    NavigationLink { ReadAlongStars(profile: profile, store: store, books: books) } label: {
                        HStack(spacing: 10) {
                            CottageAvatar(outfit: outfit).frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("故事小屋")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(ink)
                                    .lineLimit(1)
                                if let day = activity.lastSurprise, day < Calendar.current.startOfDay(for: Date()) {
                                    Text("昨晚的星星来啦")
                                        .font(.caption)
                                        .foregroundStyle(accent)
                                        .lineLimit(1)
                                } else {
                                    Label("\(activity.starCount) 颗星 · 换装", systemImage: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(muted)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(muted)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
                        .background(SproutTheme.day.sky, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                }
                NavigationLink {
                    ReadAlongShelf(store: store, editions: editions, favoritesOnly: true) { ReadAlongStudioView(store: store) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "heart.fill")
                            .font(.body.bold())
                            .foregroundStyle(SproutTheme.hex(0xD85A4A))
                            .frame(width: 38, height: 38)
                            .background(.white.opacity(0.85), in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("我的收藏")
                                .font(.subheadline.bold())
                                .foregroundStyle(ink)
                                .lineLimit(1)
                            Text(favoriteBookCount > 0 ? "已收藏 \(favoriteBookCount) 本" : "喜欢的常听绘本")
                                .font(.caption)
                                .foregroundStyle(muted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(muted)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
                    .background(SproutTheme.hex(0xFFE8E2), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
            }
        }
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

    private var featuredStoryBanner: some View {
        let currentID = featuredSamples.contains(where: { $0.id == selectedSampleID })
            ? selectedSampleID : (featuredSamples.first?.id ?? "")
        let currentIndex = featuredSamples.firstIndex(where: { $0.id == currentID }) ?? 0
        let selection = Binding<String>(get: { currentID }, set: { selectedSampleID = $0 })
        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader("家庭故事 · 中文精选",
                          subtitle: "左右滑动选故事 · 点封面听读",
                          badge: "\(currentIndex + 1) / \(featuredSamples.count)")
            TabView(selection: selection) {
                ForEach(featuredSamples) { book in
                    Button { activeSample = book } label: {
                        featuredSlide(book)
                    }
                    .buttonStyle(.plain)
                    .tag(book.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: typeSize.isAccessibilitySize ? bannerHeight * 1.45 : bannerHeight)
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .modifier(SproutCard(radius: 22))
            .accessibilityIdentifier("readAlong.storyBanner")
            if featuredSamples.count > 1 {
                HStack(spacing: 5) {
                    ForEach(featuredSamples) { item in
                        let active = item.id == currentID
                        Capsule().fill(accent.opacity(active ? 1 : 0.22))
                            .frame(width: active ? 16 : 6, height: 5)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            }
        }
    }

    private func featuredSlide(_ book: CottageSample) -> some View {
        let topicLabel = book.topic.isEmpty ? "成长故事" : book.topic
        let footerLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .overlay {
                        if let url = ReadAlongBook.media(book.cover),
                           let art = UIImage(contentsOfFile: url.path) {
                            Image(uiImage: art)
                                .resizable()
                                .scaledToFill()
                        } else {
                            SproutTheme.day.cream
                                .overlay { SproutMascot(pose: .holdBook, size: 56) }
                        }
                    }
                    .clipped()
                HStack(spacing: 6) {
                    Text(topicLabel)
                        .font(.caption.bold())
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(SproutTheme.day.card.opacity(0.92), in: Capsule())
                    Spacer(minLength: 0)
                    Text("中文精选")
                        .font(.caption2.bold())
                        .foregroundStyle(ink)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(SproutTheme.day.cream.opacity(0.92), in: Capsule())
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footerLayout {
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title)
                        .font(SproutTheme.bookTitle)
                        .foregroundStyle(ink)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    Text("16 页 · 约 4 分钟 · \(book.narrationLabel)")
                        .font(.caption)
                        .foregroundStyle(muted)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Label("立即翻看", systemImage: "play.fill")
                    .font(.caption.bold())
                    .foregroundStyle(ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(SproutTheme.day.homeAction, in: Capsule())
                    .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(SproutTheme.day.card)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(topicLabel)，\(book.title)，16 页，约 4 分钟，\(book.narrationLabel)，立即翻看")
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
        let daily = homeBooks.first { $0.versionID == pick }
        let suggested = tonightBooks.first ?? homeBooks.first { $0.versionID == revision } ?? daily ?? homeBooks.first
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
        let pool = listeningRange.pool(homeBooks) { .init(locale: $0.language) }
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
            familyProgress = preferences.familyBookmarks
            moonBook = preferences.moonLetter?.book
            activity = preferences.activity
            outfit = preferences.outfit
            let next = preferences.tonight
            if next != tonight { tonight = next }
        } else {
            activity = .init()
            moonBook = nil
            familyProgress = [:]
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
                Text(trial ? "内置中英文绘本库 · 试听 3 本" : (books.isEmpty ? "内置中英文经典绘本库" : "内置中英文经典绘本 · \(books.count) 本"))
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
    var suggestedTopic: String? = nil

    var body: some View {
        let stacked = expanded || typeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            ParentAccessLink(StoryHomeAction.create.title, systemImage: "paintbrush.fill", iconOnly: true) {
                ReadAlongStudioView(store: store, suggestedTopic: suggestedTopic)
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
    var suggestedTopic: String? = nil
    @ObservedObject private var client = FamilyVoiceClient.shared
    @StateObject private var editions = ReadAlongEditions()

    private var resolvedTopicTitle: String? {
        guard let raw = suggestedTopic?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return FamilyScenario.all.first(where: { $0.id == raw })?.title ?? raw
    }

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
                if let topicTitle = resolvedTopicTitle {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.subheadline.bold())
                            .foregroundStyle(SproutTheme.hex(0x63419E))
                            .frame(width: 34, height: 34)
                            .background(.white.opacity(0.85), in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("同主题灵感 · \(topicTitle)")
                                .font(.subheadline.bold())
                                .foregroundStyle(SproutTheme.day.ink)
                            Text("已选好主题，点「宝贝当主角」接着创作。")
                                .font(SproutTheme.meta)
                                .foregroundStyle(SproutTheme.day.secondary)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(SproutTheme.day.lavender.opacity(0.75), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
                StoryCreationActions(store: store, expanded: true, suggestedTopic: suggestedTopic)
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

private struct MoonLetterSetup: View {
    @ObservedObject var store: LibraryStore
    let profile: UUID
    @State private var name = ""
    @State private var saved: MoonLetter?
    @State private var look = CottageWardrobe()
    @State private var openedBook: CottageSample?
    @State private var deleting = false
    private var prefs: ReadAlongLocalPreferences { .init(profile: profile) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let letter = MoonLetter(look: look, nickname: name, interests: prefs.storyInterests)
                if let book = letter.book {
                    if let url = ReadAlongBook.media(book.cover), let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 22))
                    }
                    Text(book.title).font(SproutTheme.bookTitle)
                    Text("爸爸出差的第二晚，云把月亮藏起来了。看不见月亮，还能把晚安送给爸爸吗？")
                    TextField("宝贝的小名（可选）", text: $name).textFieldStyle(.roundedBorder)
                        .onChange(of: name) { name = String(name.prefix(12)) }
                    Label(look.storyCastDescription, systemImage: "person.crop.circle")
                    Text("沿用故事小屋的主角和伙伴。16 页预绘插画，本机朗读，服饰跟随剧情。每个档案保留一本，昵称仅存本机。")
                        .font(.footnote)
                    NavigationLink {
                        FamilyClosingSettings(preferences: prefs)
                    } label: {
                        Label("录一句晚安 · 夜读结束后播放", systemImage: "mic.fill").frame(minHeight: 44)
                    }
                    Button(saved == nil ? "保存并开始读" : (saved == letter ? "继续读" : "替换本机版本并开始读")) {
                        guard profile == store.family?.profileID else { return }
                        prefs.moonLetter = letter
                        saved = letter
                        openedBook = book
                    }.buttonStyle(ReadAlongJelly(tone: .honey))
                    if saved != nil {
                        Button("删除这本专属故事", role: .destructive) { deleting = true }
                    }
                }
            }.padding(20)
        }
        .background(SproutTheme.day.background)
        .navigationTitle("给宝贝的月亮口袋")
        .onAppear {
            look = prefs.outfit
            saved = prefs.moonLetter
            if name.isEmpty { name = saved?.name ?? prefs.preferences.string(forKey: prefs.activityKey + ".heroName") ?? "" }
        }
        .confirmationDialog("删除本机故事和阅读进度？", isPresented: $deleting) {
            Button("删除", role: .destructive) {
                prefs.moonLetter = nil
                saved = nil
                name = ""
            }
        }
        .sheet(item: $openedBook) { book in SampleReader(book: book, store: store) }
    }
}
