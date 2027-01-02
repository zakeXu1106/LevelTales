import AVFoundation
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
    private var featuredSamples: [CottageSample] {
        CottageSample.collection.filter { !$0.lines.isEmpty }.map { $0.featuring(outfit.portrait) }
    }
    @State private var selectedSampleID = "brush"
    @State private var browsing = false
    @State private var browseAfterReading = false
    @State private var manualChoice = false
    @State private var nickname = ""
    @State private var recordings = 0
    @State private var familyProgress = [String: FamilyBookmark]()
    @State private var personalBooks = [CottageSample]()
    @State private var showOptions = false
    @State private var activeSample: CottageSample?
    @State private var creationTopic: String?
    @State private var pendingCreationTopic: String?
    @ScaledMetric(relativeTo: .body) private var bannerHeight: CGFloat = 236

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
            if browseAfterReading {
                browseAfterReading = false
                browsing = true
            } else if let pending = pendingCreationTopic {
                pendingCreationTopic = nil
                creationTopic = pending
            }
        }) { sample in
            FamilyStoryEntry(book: sample, store: store, choose: showOptions, onBrowse: { browseAfterReading = true }, onCreateSameTopic: sample.personalHero != nil ? nil : { topic in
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
        .onChange(of: store.family?.profileID) { manualChoice = false; refreshTonight() }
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
            VStack(alignment: .leading, spacing: 14) {
                if !featuredSamples.isEmpty {
                    featuredStoryBanner
                }
                StoryCreationActions(store: store, suggestedTopic: featuredSamples.first { $0.id == selectedSampleID }?.id, nickname: nickname, copies: personalBooks.count, recordings: recordings)
                contextualSection(evening: evening, suggestion: suggestion)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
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
        let hasHistory = !familyProgress.isEmpty || !store.recentListening(in: homeBooks).isEmpty
        if hasHistory || bedtimeBook != nil {
            VStack(alignment: .leading, spacing: 10) {
                if hasHistory {
                    HStack {
                        Text("最近收听").font(.headline)
                        Spacer()
                        NavigationLink { ReadAlongListeningHistory(store: store) } label: {
                            Label("全部记录", systemImage: "clock").font(.subheadline).frame(minHeight: 44)
                        }
                    }
                }
                if let (book, mark) = familyRead,
                   mark.updated >= (resume?.visit.lastHeardAt ?? resume?.visit.updatedAt ?? .distantPast) {
                    Button { showOptions = false; activeSample = book } label: {
                        FamilyListenRow(book: book, mark: mark).padding(12).modifier(SproutCard(radius: 20))
                    }.buttonStyle(.plain)
                } else if let resume {
                    continueListeningCard(book: resume.book, visit: resume.visit)
                } else if let bedtimeBook {
                    bedtimeShortcutCard(suggestion: bedtimeBook)
                }
            }
        }
    }

    private var latestFamilyRead: (CottageSample, FamilyBookmark)? {
        let all = featuredSamples + personalBooks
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
                        Text(displayTitle)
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
                    .labelStyle(.iconOnly)
                    .font(.caption.bold())
                    .foregroundStyle(ink)
                    .frame(width: 38, height: 38)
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
                let hour = Calendar.current.component(.hour, from: Date())
                let hello = evening ? "晚安" : (hour < 12 ? "早安" : hour < 18 ? "下午好" : "晚上好")
                Text(hello + "，" + (nickname.isEmpty ? "小主角" : nickname))
                    .lineLimit(1).minimumScaleFactor(0.72)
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
        let selection = Binding<String>(get: { currentID }, set: { manualChoice = true; selectedSampleID = $0 })
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("今天，宝贝遇到了什么？").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button { browsing = true } label: {
                    HStack(spacing: 4) {
                        Text("更多故事")
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }.font(.subheadline.bold()).foregroundStyle(accent).frame(minHeight: 44)
                }
                .sheet(isPresented: $browsing) {
                    storyPicker(selection)
                        .presentationDetents([.fraction(0.75), .large])
                        .presentationDragIndicator(.visible)
                }
            }
            TabView(selection: selection) {
                ForEach(featuredSamples) { book in
                    featuredSlide(book)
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

    private func storyPicker(_ selection: Binding<String>) -> some View {
        let shortStories = featuredSamples.filter(\.isShortStory)
        let warmStories = featuredSamples.filter { !$0.isShortStory }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("宝贝最近怎么啦？").font(.title2.bold())
                Spacer()
                Button { browsing = false } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                        .background(.white, in: Circle())
                }.accessibilityLabel("关闭")
            }
            Text("挑一个故事，陪宝贝慢慢长大").foregroundStyle(muted)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !shortStories.isEmpty {
                        storyPickerSection(
                            title: "趣味小故事",
                            subtitle: "刷牙、轮流玩、打针和哄奶嘴睡觉",
                            books: shortStories,
                            selection: selection
                        )
                    }
                    if !warmStories.isEmpty {
                        storyPickerSection(
                            title: "睡前温情共读",
                            subtitle: "入园、怕黑、想爸爸、二胎，窝被窝慢慢听",
                            books: warmStories,
                            selection: selection
                        )
                    }
                }.padding(.vertical, 8)
            }
        }.padding(.horizontal, 18).padding(.top, 20)
            .foregroundStyle(ink).background(paper.ignoresSafeArea())
    }

    private func storyPickerSection(
        title: String,
        subtitle: String,
        books: [CottageSample],
        selection: Binding<String>
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.caption).foregroundStyle(muted)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12),
                                     count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 14) {
                ForEach(books) { book in
                    let selected = selection.wrappedValue == book.id
                    let shape = RoundedRectangle(cornerRadius: 18)
                    Button {
                        selection.wrappedValue = book.id
                        browsing = false
                    } label: {
                        VStack(spacing: 0) {
                            Color.clear.aspectRatio(1.65, contentMode: .fit)
                                .overlay {
                                    if let url = ReadAlongBook.media(book.cover), let image = UIImage(contentsOfFile: url.path) {
                                        Image(uiImage: image).resizable().scaledToFill()
                                    }
                                }.clipped()
                            VStack(alignment: .leading, spacing: 3) {
                                Text(book.guide.situation)
                                    .font(.caption.bold())
                                    .foregroundStyle(accent)
                                    .lineLimit(1)
                                Text(book.title)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(ink)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                                Text("\(book.lines.count) 页 · \(book.editionTime)")
                                    .font(.caption2)
                                    .foregroundStyle(muted)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                        }.background(.white).clipShape(shape)
                        .overlay(shape.strokeBorder(selected ? accent : Color.clear, lineWidth: 3))
                        .overlay(alignment: .topTrailing) {
                            if selected {
                                Image(systemName: "checkmark.circle.fill").font(.title2)
                                    .foregroundStyle(accent, .white).padding(7)
                            }
                        }
                    }.buttonStyle(.plain)
                        .accessibilityLabel("\(book.title)，\(book.guide.situation)")
                        .accessibilityValue(selected ? "已选中" : "")
                }
            }
        }
    }

    private func featuredSlide(_ book: CottageSample) -> some View {
        let topicLabel = book.guide.situation
        let footerLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return VStack(alignment: .leading, spacing: 0) {
            Button { showOptions = true; activeSample = book } label: {
                ZStack(alignment: .top) {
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
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(SproutTheme.day.card.opacity(0.92), in: Capsule())
                        Spacer(minLength: 4)
                        Text("✨ \(book.featuredHeroName)出演")
                            .font(.caption2.bold())
                            .foregroundStyle(ink)
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(SproutTheme.day.card.opacity(0.9), in: Capsule())
                    }
                    .padding(10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }.accessibilityLabel("\(book.title)，\(book.featuredHeroName)出演，查看故事详情")
            footerLayout {
                Button { showOptions = true; activeSample = book } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(book.title)
                            .font(.headline)
                            .foregroundStyle(ink)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        if !book.hook.isEmpty {
                            Text(book.hook)
                                .font(.caption)
                                .foregroundStyle(ink.opacity(0.8))
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("\(book.lines.count) 页 · \(book.editionTime) · \(book.editionLabel)")
                            .font(.caption2)
                            .foregroundStyle(muted)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.accessibilityHint("查看故事详情")
                Button {
                    showOptions = false
                    activeSample = book
                } label: {
                    Image(systemName: "play.fill")
                        .font(.caption.bold())
                        .foregroundStyle(ink)
                        .frame(width: 44, height: 44)
                        .background(SproutTheme.day.homeAction, in: Capsule())
                        .fixedSize()
                }.accessibilityLabel("播放" + book.title)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(SproutTheme.day.card)
        }
        .contentShape(Rectangle())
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
            personalBooks = preferences.personalBooks
            nickname = (preferences.preferences.string(forKey: preferences.activityKey + ".personalName")
                ?? preferences.preferences.string(forKey: preferences.activityKey + ".heroName") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let files = personalBooks.flatMap { [preferences.greeting($0.id, opening: true), preferences.greeting($0.id, opening: false)] }
            recordings = (files + [preferences.goodnightFile]).filter { FileManager.default.fileExists(atPath: $0.path) }.count
            if !manualChoice && activeSample == nil && !browsing {
                let recent = latestFamilyRead?.0.originalID
                let last = (featuredSamples + personalBooks).filter { familyProgress[$0.id]?.complete == true }
                    .max { (familyProgress[$0.id]?.updated ?? .distantPast) < (familyProgress[$1.id]?.updated ?? .distantPast) }
                let night = SampleReaderDefaults.isDefaultNightReading()
                let counts = preferences.activity.completions ?? [:]
                let favorite = (featuredSamples + personalBooks).map { book in
                    (book.originalID, counts[SampleCompletionRecorder.bookID(for: book.id)]?.count ?? 0)
                }.filter { $0.1 >= 2 }.max { $0.1 < $1.1 }
                selectedSampleID = CottageSample.suggestion(night: night, recent: recent,
                    completed: last?.originalID, favorite: favorite?.0, available: featuredSamples.map(\.id)) ?? "brush"
            }
            activity = preferences.activity
            outfit = preferences.outfit
            let next = preferences.tonight
            if next != tonight { tonight = next }
        } else {
            activity = .init()
            personalBooks = []
            nickname = ""; recordings = 0
            familyProgress = [:]
            tonight = []
        }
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

    var nickname = ""
    var copies = 0
    var recordings = 0
    private var prompt: String? {
        guard !expanded, let book = CottageSample.collection.first(where: { $0.id == suggestedTopic }) else { return nil }
        return "让" + (nickname.isEmpty ? "宝贝" : nickname) + book.guide.action
    }

    var body: some View {
        let stacked = expanded || typeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            ParentAccessLink(StoryHomeAction.create.title, systemImage: "paintbrush.fill", iconOnly: true) {
                if !expanded, let profile = store.family?.profileID,
                   let book = CottageSample.collection.first(where: { $0.id == suggestedTopic && !$0.lines.isEmpty }) {
                    FamilyPersonalSetup(store: store, profile: profile, original: book, offerStudio: true)
                } else {
                    ReadAlongStudioView(store: store, suggestedTopic: suggestedTopic)
                }
            }
            .buttonStyle(StoryActionStyle(action: .create, wide: stacked, detail: prompt, count: copies))
            .accessibilityLabel(StoryHomeAction.create.spokenLabel(preview: ProductScope.current.localPreview))
            .accessibilityHint("需要家长验证")
            .accessibilityIdentifier("readAlong.createBook")
            ParentAccessLink(StoryHomeAction.family.title, systemImage: "mic.fill", iconOnly: true) {
                FamilyVoiceView()
            }
            .buttonStyle(StoryActionStyle(action: .family, wide: stacked, detail: recordings > 0 ? "已录好 " + String(recordings) + " 段问候" : "用熟悉的声音说晚安"))
            .accessibilityLabel(StoryHomeAction.family.spokenLabel(preview: ProductScope.current.localPreview))
            .accessibilityHint("需要家长验证")
            .accessibilityIdentifier("readAlong.familyVoice")
        }
    }
}

private struct StoryActionStyle: ButtonStyle {
    let action: StoryHomeAction
    let wide: Bool
    var detail: String? = nil
    var count = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    private var story: Bool { action == .create }
    private var artwork: String { story ? "Family/Baby/cover.jpg" : "Family/Trip/3.jpg" }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let row = wide && !typeSize.isAccessibilitySize
        let layout = row ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            SproutTheme.day.cream
                .overlay {
                    if let url = ReadAlongBook.media(artwork), let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: story ? "book.fill" : "waveform").foregroundStyle(SproutTheme.day.accent)
                    }
                }
                .frame(width: row ? 126 : nil, height: row ? 104 : 94)
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    if !typeSize.isAccessibilitySize {
                        Label(count > 0 ? "已定制 " + String(count) + " 本" : action.badgeText(preview: ProductScope.current.localPreview), systemImage: story ? "sparkles" : "waveform")
                            .font(.caption2.bold()).labelStyle(.titleAndIcon)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(SproutTheme.day.background.opacity(0.96), in: Capsule())
                            .padding(8)
                    }
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 3) {
                    Text(action.title).font(.headline.bold())
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(SproutTheme.day.accent)
                }
                if typeSize.isAccessibilitySize { Text(action.badgeText(preview: ProductScope.current.localPreview)).font(.caption.bold()) }
                Text(detail ?? action.subtitle(preview: ProductScope.current.localPreview))
                    .font(.caption).foregroundStyle(SproutTheme.day.secondary)
            }
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(SproutTheme.day.ink)
        .background(SproutTheme.day.card).clipShape(shape)
        .overlay(shape.strokeBorder(SproutTheme.day.ink.opacity(0.06)))
        .shadow(color: Color.brown.opacity(0.08), radius: 7, y: 3)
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

    @State private var selectedFamily: CottageSample?

    var body: some View {
        let books = store.historyBooks(signedIn: client.fullCatalogAccess)
        let history = store.recentListening(in: books)
        let versions = Set(books.map(\.versionID))
        let visits = store.visits.filter {
            $0.profileID == store.family?.profileID && $0.remoteScope == nil && versions.contains($0.versionID)
        }
        let seconds = visits.reduce(0.0) { $0 + $1.activeSeconds }
        return List {
            Section("其他绘本 · 本机统计") {
                LabeledContent("累计共读（含看图）", value: "\(Int(seconds / 60)) 分钟")
                LabeledContent("读完的绘本", value: "\(Set(visits.filter { $0.finishedAt != nil }.map(\.versionID)).count) 本")
            }
            if let profile = store.family?.profileID {
                let prefs = ReadAlongLocalPreferences(profile: profile)
                let marks = prefs.familyBookmarks
                let currentPortrait = prefs.outfit.portrait
                let family = (CottageSample.collection.map { $0.featuring(currentPortrait) } + prefs.personalBooks)
                    .filter { marks[$0.id] != nil }
                    .sorted { (marks[$0.id]?.updated ?? .distantPast) > (marks[$1.id]?.updated ?? .distantPast) }
                if !family.isEmpty {
                    Section("家庭故事") {
                        ForEach(family) { book in
                            Button { selectedFamily = book } label: {
                                FamilyListenRow(book: book, mark: marks[book.id])
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            Section("其他绘本") {
                if history.isEmpty { Text("还没有其他绘本的记录") }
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
        }.storyFormStyle().navigationTitle("全部记录")
        .toolbar(.visible, for: .navigationBar)
        .sheet(item: $selectedFamily) { SampleReader(book: $0, store: store, autoplay: true) }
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

struct FamilyListenRow: View {
    let book: CottageSample
    let mark: FamilyBookmark?

    var body: some View {
        HStack(spacing: 12) {
            sampleArt(book.cover).frame(width: 60, height: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).font(.subheadline.bold()).lineLimit(2)
                if let mark, !mark.complete, !book.lines.isEmpty {
                    let safePage = min(max(0, mark.page), max(0, book.lines.count - 1))
                    HStack {
                        Text("第 \(safePage + 1) / \(book.lines.count) 页").font(.caption)
                        ProgressView(value: Double(safePage + 1), total: Double(max(1, book.lines.count)))
                            .frame(maxWidth: 88)
                    }
                } else {
                    Text(mark == nil ? "\(book.lines.count) 页 · \(book.paceLabel) · \(book.editionLabel)" : "已读完 · 再听一次").font(.caption)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "play.fill").font(.caption.bold()).frame(width: 36, height: 36)
                .background(SproutTheme.day.homeAction, in: Circle())
        }.contentShape(Rectangle())
    }
}

struct FamilyStoryEntry: View {
    let book: CottageSample
    var store: LibraryStore?
    var choose = true
    var onBrowse: (() -> Void)? = nil
    var onCreateSameTopic: ((String) -> Void)? = nil
    @State private var reading = false
    @State private var chosenCopy: CottageSample?
    @State private var entryMode: SampleReadingMode?
    @Environment(\.dismiss) private var dismiss

    private var ageSummary: String {
        switch book.originalID {
        case "pacifier": return "1.5–3.5 岁"
        case "baby": return "3–6 岁"
        default: return "2–6 岁"
        }
    }

    var body: some View {
        if choose, !reading, let store, let profile = store.family?.profileID, book.personalHero == nil {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        sampleArt(book.cover)
                        Text(book.title).font(SproutTheme.bookTitle)
                        let prefs = ReadAlongLocalPreferences(profile: profile)
                        let saved = prefs.personalization(for: book.id)
                        Text("\(book.paceLabel) · \(ageSummary) · \(book.lines.count) 页 · \(book.editionTime)")
                            .font(.subheadline).foregroundStyle(SproutTheme.day.secondary)
                        Text("适合这样的宝贝 · " + book.guide.situation).font(.headline)
                        Text(book.guide.summary).font(.body)
                        let opening = book.simpleLine(0)
                        if !opening.isEmpty {
                            Text(opening)
                                .font(.body).lineSpacing(4)
                                .padding(14).background(SproutTheme.day.cream, in: RoundedRectangle(cornerRadius: 16))
                        }
                        if let saved {
                            Button {
                                chosenCopy = book.personalized(saved)
                                entryMode = .listen
                                reading = true
                            } label: {
                                Label("听" + saved.name + "的专属版", systemImage: "headphones")
                                    .frame(maxWidth: .infinity)
                            }.buttonStyle(ReadAlongJelly(tone: .honey))
                        }
                        Button {
                            entryMode = .listen
                            reading = true
                        } label: {
                            Label("听故事 · \(book.editionLabel)", systemImage: "headphones").frame(maxWidth: .infinity)
                        }.buttonStyle(ReadAlongJelly(tone: saved == nil ? .honey : .green))
                        Button {
                            entryMode = .parentRead
                            reading = true
                        } label: {
                            Label("爸妈亲读 · 一起演故事", systemImage: "person.2.fill").frame(maxWidth: .infinity)
                        }.buttonStyle(ReadAlongJelly(tone: .green))
                        ParentAccessLink(saved == nil ? "让宝贝当主角" : "修改专属故事", systemImage: "sparkles") {
                            FamilyPersonalSetup(store: store, profile: profile, original: book)
                        }.font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                            .background(SproutTheme.day.mint, in: RoundedRectangle(cornerRadius: 18))
                        Text("用宝贝的小名和伙伴改编，保存到「我的绘本」。").font(.footnote)
                        DisclosureGroup("给爸爸妈妈的小提示") {
                            Text("读完可以轻轻问一句：“" + book.guide.invitation + "” 不急着等答案。")
                                .padding(.top, 8)
                        }
                    }.padding(20)
                }.background(SproutTheme.day.background).navigationTitle(book.topic)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            }
        } else {
            SampleReader(book: chosenCopy ?? book, store: store, onBrowse: onBrowse, onCreateSameTopic: chosenCopy == nil ? onCreateSameTopic : nil, autoplay: entryMode != .parentRead, entryMode: entryMode)
        }
    }
}

struct FamilyPersonalSetup: View {
    @ObservedObject var store: LibraryStore
    let profile: UUID
    let original: CottageSample
    var offerStudio = false
    @State private var name = ""
    @ObservedObject private var moonClient = FamilyVoiceClient.shared
    @State private var saved: MoonLetter?
    @State private var keepPrevious = true
    @State private var archiveError = false
    @State private var archivedBooks: [CottageSample] = []
    @State private var removing: CottageSample?
    @State private var look = CottageWardrobe()
    @State private var openedBook: CottageSample?
    @State private var deleting = false
    @State private var pronunciation = ""
    @State private var pendingAlias: String?
    @State private var consent = false
    @State private var pin = ""
    @State private var selectedVoice = StoryVoicePlan.huhu
    @State private var initialized = false
    @State private var preview = DevicePageNarrator()
    @State private var cloudPreview: AVAudioPlayer?
    @State private var audition: Task<Void, Never>?
    @State private var previewError = ""

    private func stopPreview() {
        preview.stop()
        cloudPreview?.stop()
        cloudPreview = nil
        audition?.cancel()
        audition = nil
        previewError = ""
    }

    private func listenToName() {
        guard consent, parent.isOpen, profile == store.family?.profileID else { return }
        stopPreview()
        let phrase = "晚安，" + (snapshot.pronunciation ?? snapshot.name) + "，今天想听什么？"
        audition = Task { @MainActor in
            defer { if !Task.isCancelled { audition = nil } }
            do {
                let data = try await FamilyVoiceClient.shared.personalSpeech(phrase, pin: pin, version: selectedVoice)
                try Task.checkCancellation()
                guard consent, parent.isOpen, profile == store.family?.profileID else { return }
                let clip = try AVAudioPlayer(data: data)
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                try AVAudioSession.sharedInstance().setActive(true)
                guard clip.play() else { throw CocoaError(.fileReadCorruptFile) }
                cloudPreview = clip
            } catch {
                if !Task.isCancelled { previewError = (error as? VoiceFailure)?.message ?? "请确认同一 Wi-Fi、局域网权限和 Mac 防火墙，再重新配对。" }
            }
        }
    }
    @State private var pace = "自然"
    @EnvironmentObject private var parent: ParentSession

    private var snapshot: MoonLetter {
        var letter = MoonLetter(look: look, nickname: name, interests: prefs.storyInterests, ageMonths: store.ageMonths)
        let spoken = pronunciation.trimmingCharacters(in: .whitespacesAndNewlines)
        letter.pronunciation = spoken.isEmpty ? nil : spoken
        letter.bailianVoice = consent ? selectedVoice : nil
        return letter
    }

    private var narrationOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !snapshot.readingChoices.isEmpty {
                Text("小名有多种读法，选个同音词试听。书里的名字不会变。").font(.footnote)
                HStack {
                    ForEach(snapshot.readingChoices, id: \.self) { alias in
                        Button {
                            if pronunciation == alias {
                                stopPreview()
                                Task { try? await preview.speak("晚安，" + alias, language: "zh-CN") }
                            } else {
                                pronunciation = alias
                                pendingAlias = alias
                            }
                        } label: {
                            Label("像" + alias, systemImage: pronunciation == alias ? "checkmark.circle.fill" : "speaker.wave.2")
                        }.buttonStyle(.bordered)
                    }
                }
            }
            TextField("小名怎么念？例如 Zane 念作赞恩", text: $pronunciation)
                .textFieldStyle(.roundedBorder)
                .onChange(of: pronunciation) { pronunciation = String(pronunciation.prefix(16)) }
            Button("用本机声音试听小名", systemImage: "speaker.wave.2") {
                stopPreview()
                let line = "晚安，" + (snapshot.pronunciation ?? snapshot.name) + "，今天想听什么？"
                Task { try? await preview.speak(line, language: "zh-CN") }
            }
            Picker("默认语速", selection: $pace) {
                ForEach(["慢速", "自然", "轻快"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
            Toggle("用百炼童声讲这本书", isOn: $consent)
            Text("开启并点击「试听小名」或开始读，即同意通过辅助服务将试听句或缺少录音的单页文字（可能含小名和伙伴）发给阿里百炼合成。请用昵称，勿填真实身份信息。试听和新合成会消耗 Mac 所用百炼账号的额度。首次最多合成 \(original.lines.count) 页，缓存重听不扣费。")
                .font(.footnote)
            if consent {
                Picker("故事声音", selection: $selectedVoice) {
                    Text("温柔女童").tag(StoryVoicePlan.huhu)
                    Text("活泼男童").tag(StoryVoicePlan.jelly)
                }.pickerStyle(.segmented).onChange(of: selectedVoice) { stopPreview() }
                let total = original.lines.count
                let count = StoryVoicePlan(original.personalized(snapshot), profile: profile).missing.count
                Text("已有录音 \(max(0, total - count)) 页 · 待合成 \(count) 页").font(.subheadline.bold())
                #if DEBUG
                DisclosureGroup("家长设置 · 配对语音服务") {
                    Text("和 Mac 连同一 Wi-Fi，运行 Bailian-Mac.command，粘贴终端最后一整行。不要填写 API Key。").font(.footnote)
                    SecureField("Mac 辅助服务配对码", text: $pin)
                        .textFieldStyle(.roundedBorder).textInputAutocapitalization(.never)
                }
                #endif
                Button(audition == nil ? "试听小名" : "正在准备试听…") { listenToName() }
                    .disabled(audition != nil)
                if !previewError.isEmpty { Text(previewError).font(.footnote) }
                Text("需要连接语音服务。未连接时可用本机朗读，之后回这里补齐。").font(.caption)
            }
        }
    }
    private func refreshArchives() {
        archivedBooks = prefs.personalBooks.filter { $0.originalID == original.id && $0.id != original.personalID }
    }
    private var prefs: ReadAlongLocalPreferences { .init(profile: profile) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if original.id == "trip" {
                    NavigationLink {
                        ReadAlongStudioView(store: store, suggestedTopic: "trip", moonProject: true)
                    } label: {
                        Label("用家人的声音制作 AI 绘本", systemImage: "wand.and.stars")
                    }.buttonStyle(ReadAlongJelly(tone: .honey))
                    .disabled(FamilyServiceConfiguration.origin == nil)
                    if FamilyServiceConfiguration.origin == nil {
                        Text("本机预览暂不支持复刻。请使用配置了家庭服务的版本。").font(.footnote)
                    }
                    Text(moonClient.isParentSession ? "云端创作 · 需已授权音色和 \(FamilyLength.units(10)) 个绘本名额" : "需连接完整家庭服务并以家长身份登录。下方可使用本机版本。")
                        .font(.footnote)
                    Divider()
                }
                let letter = snapshot
                let book = original.personalized(letter)
                Group {
                    if let url = ReadAlongBook.media(book.cover), let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 22))
                    }
                    Text(book.title).font(SproutTheme.bookTitle)
                    Text(book.lines.first ?? "")
                    TextField("宝贝的小名（可选）", text: $name).textFieldStyle(.roundedBorder)
                        .onChange(of: name) { old, new in
                            if !old.isEmpty && old != new { pronunciation = "" }
                            stopPreview()
                            name = String(new.prefix(12))
                        }
                    HStack {
                        CottagePortrait(portrait: letter.portrait, size: 50, hat: letter.hat)
                        Text(look.storyCastDescription)
                    }
                    narrationOptions
                    Text("全书沿用主角的故事穿搭。修改后可保留原来的版本。")
                        .font(.footnote)

                    Text("可以这样说晚安").font(.headline)
                    Text("“" + original.goodnightPrompt + "”").font(.body)
                    if saved == nil || saved == letter {
                        NavigationLink {
                            FamilyClosingSettings(preferences: prefs, storyID: original.personalID)
                        } label: {
                            Label("录制这本书的开场和晚安", systemImage: "mic.fill").frame(minHeight: 44)
                        }
                    } else {
                        Text("保存新版后，再为新版单独录制开场和晚安。").font(.footnote)
                    }
                    if let saved, saved != letter {
                        Toggle("保留修改前的版本", isOn: $keepPrevious)
                        Text(keepPrevious ? "旧版、进度和录音会另存到本机。新旧两版都沿用当前问候。" : "将覆盖旧版并重置进度，保留当前问候。")
                            .font(.footnote)
                    }
                    if archiveError { Text("旧版保存失败，请检查可用空间。原故事没有替换。") }
                    Button(saved == nil ? "存入我的绘本并开始读" : (saved == letter ? "继续读" : keepPrevious ? "另存新版并开始读" : "替换旧版并开始读")) {
                        guard parent.isOpen, profile == store.family?.profileID else { return }
                        if let saved, saved != letter, keepPrevious {
                            do { try prefs.archiveCurrent(original) }
                            catch { archiveError = true; return }
                        }
                        archiveError = false
                        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            prefs.preferences.set(letter.name, forKey: prefs.activityKey + ".personalName")
                        }
                        stopPreview()
                        prefs.preferredPace = pace
                        prefs.preferences.set(letter.pronunciation, forKey: prefs.activityKey + ".spokenName")
                        prefs.savePersonalization(letter, for: original)
                        StoryVoicePlan(book, profile: profile).prune()
                        saved = letter
                        refreshArchives()
                        openedBook = book
                    }.buttonStyle(ReadAlongJelly(tone: .honey))
                    if offerStudio {
                        NavigationLink("换个创意 · 进入绘本创作") {
                            ReadAlongStudioView(store: store, suggestedTopic: original.id)
                        }.frame(minHeight: 44)
                    }
                    if saved != nil {
                        Button("删除当前专属版", role: .destructive) { deleting = true }
                    }
                    ForEach(archivedBooks) { copy in
                        HStack {
                            Text(copy.title)
                            Spacer()
                            Button("删除旧版", role: .destructive) { removing = copy }
                        }
                    }
                }
            }.padding(20)
        }
        .background(SproutTheme.day.background)
        .navigationTitle("宝贝当主角")
        .onAppear {
            guard !initialized else { return }
            initialized = true
            pace = prefs.preferredPace
            look = prefs.outfit
            saved = prefs.personalization(for: original.id)
            refreshArchives()
            pronunciation = saved?.pronunciation ?? (saved == nil ? prefs.preferences.string(forKey: prefs.activityKey + ".spokenName") ?? "" : "")
            selectedVoice = saved?.bailianVoice ?? StoryVoicePlan.huhu
            consent = saved?.bailianVoice != nil
            if name.isEmpty {
                name = saved?.name ?? prefs.preferences.string(forKey: prefs.activityKey + ".personalName")
                    ?? prefs.preferences.string(forKey: prefs.activityKey + ".heroName") ?? ""
            }
        }
        .confirmationDialog("删除旧版、进度和录音？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { copy in
            Button("删除旧版", role: .destructive) {
                guard parent.isOpen, profile == store.family?.profileID else { return }
                prefs.deleteArchive(copy)
                if prefs.personalBooks.isEmpty {
                    prefs.preferences.removeObject(forKey: prefs.activityKey + ".personalName")
                    prefs.preferences.removeObject(forKey: prefs.activityKey + ".spokenName")
                }
                refreshArchives()
            }
        }
        .confirmationDialog("删除当前版本、进度和录音？", isPresented: $deleting) {
            Button("删除", role: .destructive) {
                guard parent.isOpen, profile == store.family?.profileID else { return }
                prefs.savePersonalization(nil, for: original)
                if prefs.personalBooks.isEmpty { prefs.preferences.removeObject(forKey: prefs.activityKey + ".personalName") }
                if prefs.personalBooks.isEmpty { prefs.preferences.removeObject(forKey: prefs.activityKey + ".spokenName") }
                pronunciation = ""
                consent = false
                saved = nil
                name = ""
            }
        }
        .onDisappear { stopPreview() }
        .onChange(of: consent) { stopPreview() }
        .onChange(of: pronunciation) {
            stopPreview()
            if let alias = pendingAlias, pronunciation == alias {
                Task { try? await preview.speak("晚安，" + alias, language: "zh-CN") }
            }
            pendingAlias = nil
        }
        .onChange(of: parent.isOpen) { if !parent.isOpen { stopPreview() } }
        .sheet(item: $openedBook) { book in
            SampleReader(book: book, store: store, autoplay: true, prepareVoice: consent, speechPin: pin)
        }
    }
}
