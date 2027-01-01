import AVFoundation
import SwiftUI

@MainActor
final class ReadAlongEditions: ObservableObject {
    @Published private(set) var voices: [FamilyVoiceClient.ListeningVoice] = []
    @Published private(set) var byBook: [UUID: [FamilyVoiceClient.Narration]] = [:]

    func reload(_ books: [LibraryBook], client: FamilyVoiceClient) async {
        let generation = client.generation
        guard client.connected else { clear(); return }
        let fetched = try? await client.listeningVoices()
        guard !Task.isCancelled, client.generation == generation else { return }
        if let fetched { voices = fetched }
        var result = [UUID: [FamilyVoiceClient.Narration]]()
        for book in books {
            guard !Task.isCancelled, client.generation == generation else { return }
            if let editions = try? await client.narrations(for: book.readAlongVoiceBook), !editions.isEmpty {
                result[book.versionID] = editions
            }
        }
        guard !Task.isCancelled, client.generation == generation else { return }
        byBook = result
    }

    func clear() { byBook = [:]; voices = [] }

    func latest(for voice: String, in books: [LibraryBook]) -> (LibraryBook, FamilyVoiceClient.Narration)? {
        books.flatMap { book in
            byBook[book.versionID, default: []].filter { $0.voiceIds?.contains(voice) == true }.map { (book, $0) }
        }.max { ($0.1.createdAt ?? 0) < ($1.1.createdAt ?? 0) }
    }
}

extension LibraryBook {
    @MainActor var approvedNarration: ReadAlongApprovedAudio.Story {
        .init(version: versionID, language: language, pages: pages,
              cacheScope: FamilyVoiceClient.shared.narrationCacheScope)
    }

    @MainActor var listeningAudio: ListeningAudio {
        var usePreview = false
        #if DEBUG
        usePreview = ProductScope.current.localPreview && PreviewVoicesStore.shared.role(for: versionID) == nil
        #endif
        return ListeningAudio(approved: approvedNarration, pages: pages, usePreview: usePreview)
    }

    var narrationContext: NarrationContext { .init(version: versionID, locale: language) }

    @MainActor func routedVoice(months: Int?, manual: NarratorRole? = nil) -> NarrationResolution {
        let settings = NarratorSettings.load(owner: FamilyVoiceClient.shared.narrationCacheScope)
        let role = settings.select(narrationContext, months: months, hasFamily: false,
                                   minute: NarratorSettings.localMinute(), manual: manual)
        let choice = NarrationVariant(role: role, accent: settings.accent)
        var demoFamily = false
        #if DEBUG
        demoFamily = ProductScope.current.localPreview && manual == nil &&
            PreviewVoicesStore.shared.role(for: versionID) != nil
        #endif
        let tracks = ReadAlongApprovedAudio.BookDefault.editions(version: versionID, months: months)
        let selected = tracks.first { $0.voice == settings.tracks?[versionID] }
        if manual == nil, !demoFamily,
           let special = selected ?? (settings.choices[narrationContext.key] == nil ? tracks.first : nil) {
            let audio = ListeningAudio(approved: approvedNarration, pages: pages, usePreview: false, bookDefault: special)
            return NarrationResolution(target: choice, original: audio)
        }
        return NarrationResolution(target: choice, original: listeningAudio, demoFamily: demoFamily)
    }

    var readAlongVoiceBook: VoiceBook {
        VoiceBook(id: id, versionID: versionID, title: title, locale: language, ageMonths: minAgeMonths,
                  pages: pages, isTemplate: featured, preferredVoiceID: preferredVoiceID)
    }

    @MainActor func preferredNarration(profile: UUID?) -> String? {
        if let profile, let choice = ReadAlongLocalPreferences(profile: profile).narration(for: versionID) {
            return choice
        }
        return FamilyVoiceClient.shared.edition(id, versionID)
    }

    @MainActor func automaticEdition(months: Int?, items: [FamilyVoiceClient.Narration],
                                     preferred: String?) -> String? {
        let context = narrationContext
        let settings = NarratorSettings.load(owner: FamilyVoiceClient.shared.narrationCacheScope)
        let eligible = items.filter { !$0.isFixture }
        if preferred == "device", settings.tracks?[versionID] != nil || settings.choices[context.key] == nil { return preferred }
        let role = settings.select(context, months: months,
                                   hasFamily: !eligible.isEmpty || (preferred != nil && preferred != "device"),
                                   minute: NarratorSettings.localMinute())
        guard role == .family else { return nil }
        if let preferred, preferred != "device" { return preferred }
        return eligible.sorted { $0.editionId < $1.editionId }.first?.editionId
    }

    @MainActor func listeningAction(store: LibraryStore, explicit: String? = nil,
                                    device: Bool = false, items: [FamilyVoiceClient.Narration] = []) -> (title: String, note: String, play: Bool) {
        let profile = store.family?.profileID
        let last = store.visits.first { $0.profileID == profile && $0.versionID == versionID && $0.remoteScope == nil && $0.finishedAt == nil }
        let resume = (last?.position ?? 0) > 0 || (last?.page ?? 0) > 0
        let preferred = automaticEdition(months: store.ageMonths, items: items, preferred: preferredNarration(profile: profile))
        let chosen = ReadAlongNarrationRecovery.requestedEdition(explicit: explicit,
            hasReadingPosition: resume, previous: last?.narrationEdition, preferred: preferred)
        let client = FamilyVoiceClient.shared
        if !device, let chosen, chosen != "device" {
            let availability = client.availability(chosen, for: versionID)
            if availability == .unavailable {
                return ("重新选声", "原旁白已停用，进度已保留", false)
            }
            if availability == .making {
                return ("制作中 · 选其他旁白", "家庭旁白正在制作", false)
            }
            if let local = client.offlineNarration(chosen, book: readAlongVoiceBook) {
                let date = local.expiry.formatted(.dateTime.month().day().hour().minute())
                return (resume ? "继续听" : "听\(local.label)讲", "\(local.label) · 可离线听至 \(date)", true)
            }
            if availability == .download {
                return ("下载后听", "家庭旁白可下载，保留原进度", true)
            }
            return ("检查原旁白", "需联网验证或下载，保留原进度", true)
        }
        if !device && chosen == nil && client.isMakingNarration(for: versionID) {
            return ("制作中 · 选其他旁白", "家庭旁白正在制作", false)
        }
        let listeningAudio = routedVoice(months: store.ageMonths).audio
        if listeningAudio.available {
            return (resume ? "继续听" : "开始听", listeningAudio.title, true)
        }
        return ("选择旁白", "可临时使用设备朗读", false)
    }

    var readAlongAge: String {
        if minAgeMonths == 24 && maxAgeMonths == 47 { return "2–3 岁" }
        if minAgeMonths == 48 && maxAgeMonths == 71 { return "4–5 岁" }
        if minAgeMonths >= 72 { return "6 岁以上" }
        if maxAgeMonths == 23 { return "0–1 岁" }
        if maxAgeMonths < 36 { return "0–3 岁" }
        if minAgeMonths >= 36 { return "3–6 岁" }
        return "0–6 岁"
    }

    var isOriginalReadAlong: Bool { ReadAlongBook.title(versionID) != nil }
}

@MainActor
enum ReadAlongDuration {
    private static func seconds(_ url: URL?) -> Double {
        guard let url else { return 0 }
        return (try? AVAudioPlayer(contentsOf: url).duration) ?? 0
    }

    static func pageDurations(_ book: LibraryBook, edition: String?) -> [Double]? {
        guard let edition else { return book.listeningAudio.timings }
        let pages = book.pages.indices.map {
            seconds(FamilyVoiceClient.shared.cachedPage(edition: edition, page: $0 + 1))
        }
        return pages.allSatisfy { $0 > 0 } ? pages : nil
    }

    static func label(_ book: LibraryBook, profile: UUID?, months: Int?, edition: String? = nil) -> String {
        if let edition {
            let files = book.pages.indices.compactMap {
                FamilyVoiceClient.shared.cachedPage(edition: edition, page: $0 + 1)
            }
            if files.count == book.pages.count { return formatted(files.reduce(0) { $0 + seconds($1) }) }
        }
        if let duration = book.routedVoice(months: months).audio.timings?.reduce(0, +), duration > 0 { return formatted(duration) }
        if let profile {
            let urls = book.pages.indices.compactMap {
                ReadAlongDeviceAudio.track(book: book.id, revision: book.versionID, profile: profile, page: $0)?.0
            }
            if !urls.isEmpty, urls.count == book.pages.count { return formatted(urls.reduce(0) { $0 + seconds($1) }) }
        }
        if let original = ReadAlongBook.title(book.versionID) {
            let seconds = original.pages.reduce(0) { $0 + ($1.duration ?? 0) }
            if seconds > 0 { return formatted(seconds) }
        }
        return "时长待生成"
    }

    private static func formatted(_ seconds: Double) -> String {
        if seconds < 60 { return "约 \(max(1, Int(seconds.rounded()))) 秒" }
        return "约 \(Int((seconds / 60).rounded())) 分钟"
    }
}

struct ReadAlongHomeTile: View {
    @ObservedObject var store: LibraryStore
    let book: LibraryBook
    var editions: [FamilyVoiceClient.Narration] = []
    var edition: String? = nil
    var deviceOnly = false
    var badge: ReadAlongShelfPlan.Badge?
    @Environment(\.sproutTheme) private var theme

    var body: some View {
        let action = book.listeningAction(store: store, explicit: edition, device: deviceOnly, items: editions)
        VStack(alignment: .leading, spacing: 6) {
            NavigationLink {
                ReadAlongBookDetails(store: store, book: book, initialEdition: edition, deviceOnly: deviceOnly)
                    .environment(\.sproutTheme, theme)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    cover
                    Text(book.versionID == ReadAlongBook.trialVersion ? "龟兔赛跑 · 快速版" : book.title).font(SproutTheme.bookTitle)
                        .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                    Text("\(book.readAlongAge) · \(book.pages.count) 页").font(SproutTheme.meta)
                        .foregroundStyle(theme.secondary)
                    HStack(spacing: 5) {
                        if ReadAlongBook.title(book.versionID)?.reader != nil {
                            Text("含真人版").bold().foregroundStyle(theme.accent)
                        }
                        Text(ReadAlongDuration.label(book, profile: store.family?.profileID, months: store.ageMonths))
                    }.font(SproutTheme.meta).foregroundStyle(theme.secondary)
                    progress
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityHint("查看绘本详情")
            NavigationLink {
                LibraryReaderView(store: store, book: book, autoplay: action.play, initialEdition: edition, deviceOnly: deviceOnly)
            } label: {
                Label(action.title, systemImage: action.play ? "play.fill" : "headphones").frame(maxWidth: .infinity)
            }
            .buttonStyle(ReadAlongJelly(tone: .honey, compact: true))
            alternateLengthLink
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SproutCard(radius: SproutTheme.Radius.book))
    }

    @ViewBuilder
    private var alternateLengthLink: some View {
        let showFull = book.versionID == ReadAlongBook.trialVersion
        if showFull || book.versionID == ReadAlongBook.fullRaceVersion,
           let other = store.raceBook(fullLength: showFull, signedIn: FamilyVoiceClient.shared.fullCatalogAccess) {
            NavigationLink {
                ReadAlongBookDetails(store: store, book: other, deviceOnly: deviceOnly)
                    .environment(\.sproutTheme, theme)
            } label: {
                Label(showFull ? "完整版 · 16 页" : "快速版 · 12 页", systemImage: showFull ? "book.fill" : "bolt.fill")
                    .font(.subheadline.bold()).foregroundStyle(theme.accent)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(theme.mint, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
        }
    }

    private var cover: some View {
        ReadAlongCover(book: book, profile: store.family?.profileID, ratio: 4.0 / 3.0)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(alignment: .topLeading) {
                let language = ReadAlongLanguage(locale: book.language)
                Text(language.badge).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                    .foregroundStyle(theme.ink)
                    .background(language == .chinese ? theme.cream : theme.sky, in: Capsule())
                    .padding(6)
            }
            .overlay(alignment: .bottomTrailing) {
                if !editions.isEmpty {
                    HStack(spacing: -3) {
                        ForEach(editions.prefix(3)) { narration in
                            let cached = FamilyVoiceClient.shared.cachedPage(edition: narration.editionId, page: 1) != nil
                            Image(systemName: cached ? "arrow.down.circle.fill" : "person.crop.circle.fill")
                                .font(.system(size: 17)).foregroundStyle(theme.ink)
                                .background(theme.card, in: Circle())
                        }
                    }.padding(5).accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let badge {
                    Text(badge == .resume ? "继续听" : "每日一本")
                        .font(.caption.bold()).foregroundStyle(theme.ink)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(badge == .resume ? theme.mint : theme.homeAction, in: Capsule())
                        .padding(6)
                }
            }
    }

    private var localProgress: Double {
        guard let profile = store.family?.profileID else { return 0 }
        return ReadAlongLocalPreferences(profile: profile).activity.progress(
            book: book.id, revision: book.versionID, pageCount: book.pages.count)
    }

    private var progress: some View {
        let fraction = localProgress
        return ProgressView(value: min(1, max(0, fraction)))
            .tint(theme.accent)
            .opacity(fraction > 0 ? 1 : 0)
            .accessibilityLabel(fraction >= 0.95 ? "听完了" : "收听进度")
    }
}

struct ReadAlongShelf<Creation: View>: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var editions: ReadAlongEditions
    var entryLanguage: ReadAlongLanguage?
    var topic: ReadAlongTopic?
    var favoritesOnly = false
    var creationsOnly = false
    var recommendation: UUID?
    @ViewBuilder let creation: () -> Creation
    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.sproutTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var age: ReadAlongAgeFilter = .all
    @State private var voice: ReadAlongVoiceFilter = .all
    @State private var selectedLanguage: ReadAlongLanguageRange?
    @State private var source: Source = .existing
    @State private var selectedPersonal: CottageSample?
    @State private var personalBooks = [CottageSample]()
    @State private var personalProgress = [String: FamilyBookmark]()

    private func refreshPersonal() {
        let prefs = store.family.map { ReadAlongLocalPreferences(profile: $0.profileID) }
        personalBooks = prefs?.personalBooks ?? []
        personalProgress = prefs?.familyBookmarks ?? [:]
    }
    @State private var expandedFilters = false
    @State private var chosenTopic: ReadAlongTopic?
    @State private var creationTopic: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Source: String, CaseIterable, Identifiable {
        case existing = "内置绘本"
        case created = "我的绘本"

        var id: Self { self }
        var icon: String { self == .existing ? "books.vertical.fill" : "sparkles" }
    }

    private var language: ReadAlongLanguageRange {
        if let selectedLanguage { return selectedLanguage }
        switch entryLanguage {
        case .chinese: return .chinese
        case .english: return .english
        case nil: return .all
        }
    }

    private var isSourceChooser: Bool { topic == nil && !favoritesOnly && !creationsOnly }
    private var isExistingCatalog: Bool { isSourceChooser && source == .existing }
    private var isCreatedShelf: Bool { creationsOnly || (isSourceChooser && source == .created) }

    private var createdBooksTotal: Int {
        store.playableReadAlongBooks(signedIn: client.fullCatalogAccess).filter {
            $0.source.hasPrefix("本机家庭创作") && $0.shelvedAt != nil
        }.count
    }

    private var shelfBooks: [LibraryBook] {
        var visible = store.playableReadAlongBooks(signedIn: client.fullCatalogAccess)
        if favoritesOnly, let race = visible.first(where: { ReadAlongBook.shelfVersion(for: $0.versionID) == ReadAlongBook.trialVersion }),
           let other = store.books.first(where: { $0.versionID != race.versionID && ReadAlongBook.shelfVersion(for: $0.versionID) == ReadAlongBook.trialVersion }) {
            visible.append(other)
        }
        return visible.filter { book in
            if isExistingCatalog {
                return ReadAlongBook.shelfVersions.contains(ReadAlongBook.shelfVersion(for: book.versionID)) && language.includes(.init(locale: book.language))
            }
            if isCreatedShelf {
                // Keep precisely the publication boundary of the existing My Works route.
                // Drafts and pending review belong to the gated studio, never this shelf.
                return book.source.hasPrefix("本机家庭创作") && book.shelvedAt != nil &&
                    (!isSourceChooser || language.includes(.init(locale: book.language)))
            }
            if favoritesOnly { return book.shelvedAt != nil }
            if book.isOriginalReadAlong && !ReadAlongBook.shelfVersions.contains(ReadAlongBook.shelfVersion(for: book.versionID)) { return false }
            return topic.map { ReadAlongTopic(category: book.category) == $0 } ?? true
        }
    }

    private var filtered: [LibraryBook] {
        shelfBooks.filter { book in
            let ids = editions.byBook[book.versionID, default: []].flatMap { $0.voiceIds ?? [] }
            let equipped = voice != .device || book.routedVoice(months: store.ageMonths).audio.available
            if isExistingCatalog, let chosenTopic, ReadAlongTopic(category: book.category) != chosenTopic { return false }
            return age.matches(minimum: book.minAgeMonths, maximum: book.maxAgeMonths) &&
                voice.matches(ids, hasDeviceNarration: equipped)
        }
    }

    private var title: String {
        if creationsOnly { return "我的绘本" }
        if favoritesOnly { return "我的收藏" }
        if let topic { return topic.title }
        return "故事乐园"
    }

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 16) {
                if isSourceChooser { sourceTabs }
                if isCreatedShelf {
                    if !personalBooks.isEmpty {
                        shelfSectionHeader("专属家庭故事", subtitle: "保存在本机 · 点封面继续读", count: personalBooks.count)
                        ForEach(personalBooks) { book in
                            VStack(spacing: 6) {
                                Button { selectedPersonal = book } label: {
                                    FamilyListenRow(book: book, mark: personalProgress[book.id])
                                }.buttonStyle(.plain)
                                if let original = CottageSample.collection.first(where: { $0.id == book.originalID }),
                                   let profile = store.family?.profileID {
                                    ParentAccessLink("管理专属故事", systemImage: "slider.horizontal.3") {
                                        FamilyPersonalSetup(store: store, profile: profile, original: original)
                                    }.font(.caption.bold()).frame(minHeight: 44)
                                }
                            }.padding(12).modifier(SproutCard(radius: 18))
                        }
                    }
                    if createdBooksTotal == 0 && personalBooks.isEmpty {
                        aiCreationEmptyCard
                    } else if createdBooksTotal > 0 {
                        aiCreationCompactBanner
                        if isSourceChooser { filterBar }
                        if expandedFilters || !isSourceChooser { filters }
                        shelfSectionHeader("家庭 AI 绘本", subtitle: "仅展示家长已确认上架的作品", count: filtered.count)
                        if filtered.isEmpty { empty }
                        else { bookGrid }
                    }
                } else {
                    if isSourceChooser { filterBar }
                    if expandedFilters || !isSourceChooser { filters }
                    if isExistingCatalog && !hasFilters && language.includes(.chinese) {
                        featuredFamilySection
                    }
                    if isExistingCatalog {
                        shelfSectionHeader("经典故事馆", subtitle: "内置中英文经典绘本", count: filtered.count)
                            .padding(.top, (!hasFilters && language.includes(.chinese)) ? 4 : 0)
                    }
                    if filtered.isEmpty { empty }
                    else { bookGrid }
                    if isExistingCatalog && !client.fullCatalogAccess { catalogTrialNotice }
                }
            }.padding(16).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .foregroundStyle(theme.ink)
        .background(theme.background.ignoresSafeArea())
        .tint(theme.accent)
        .fontDesign(.rounded)
        .toolbarBackground(theme.background, for: .navigationBar)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onAppear(perform: refreshPersonal)
        .onChange(of: store.family?.profileID) { selectedPersonal = nil; refreshPersonal() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)) { _ in
            refreshPersonal()
        }
        .sheet(item: $selectedPersonal, onDismiss: refreshPersonal) { SampleReader(book: $0, store: store, autoplay: true) }
        .navigationDestination(item: $creationTopic) { topic in
            ReadAlongCreationHub(store: store, suggestedTopic: topic)
        }
    }

    private func shelfSectionHeader(_ title: String, subtitle: String? = nil, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(SproutTheme.bookTitle)
                    .foregroundStyle(theme.ink)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(SproutTheme.meta)
                        .foregroundStyle(theme.secondary)
                }
            }
            Spacer(minLength: 8)
            Text("\(count) 本")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(theme.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(theme.secondarySurface, in: Capsule())
        }
    }

    private var featuredFamilySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("内置中文精选", systemImage: "sparkles")
                .font(.caption.bold())
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(theme.card, in: Capsule())
            FamilyStoryShelf(store: store, onCreateSameTopic: { topic in
                creationTopic = topic
            })
        }
        .padding(12)
        .background(theme.cream.opacity(0.45), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(theme.outline))
    }

    private var aiCreationEmptyCard: some View {
        VStack(spacing: 14) {
            SproutMascot(pose: .paint, size: 84)
            VStack(spacing: 6) {
                Text("还没有家庭 AI 绘本")
                    .font(SproutTheme.heading)
                    .foregroundStyle(theme.ink)
                Text("把宝贝设为主角，搭配爸妈的声音，创作属于你们的第一本专属绘本。")
                    .font(SproutTheme.meta)
                    .foregroundStyle(theme.secondary)
                    .multilineTextAlignment(.center)
            }
            ParentAccessLink("创作第一本 AI 绘本", systemImage: "sparkles", readAlongTone: .purple, destination: creation)
                .frame(maxWidth: .infinity)
            if ProductScope.current.localPreview {
                Text("体验作品只保存在本机，退出体验模式后会切回原书架。")
                    .font(SproutTheme.meta)
                    .foregroundStyle(theme.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Divider()
                ParentAccessLink("找回云端作品与创作进度", systemImage: "icloud.and.arrow.down") {
                    ReadAlongStudioView(store: store, libraryFirst: true)
                }
                .font(.subheadline.bold())
                .frame(minHeight: 44)
                Text("这里只展示家长已确认上架的作品，恢复或审核需要家长验证。")
                    .font(SproutTheme.meta)
                    .foregroundStyle(theme.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(theme.lavender.opacity(0.55), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(theme.ai.opacity(0.2)))
    }

    private var aiCreationCompactBanner: some View {
        let headerLayout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return VStack(alignment: .leading, spacing: 10) {
            headerLayout {
                VStack(alignment: .leading, spacing: 3) {
                    Text("家庭 AI 专属创作")
                        .font(SproutTheme.bookTitle)
                        .foregroundStyle(theme.ink)
                    Text(ProductScope.current.localPreview
                         ? "本机体验作品 · 退出体验模式后会切回原书架"
                         : "与系统内置绘本分开管理，随时再创作新故事")
                        .font(SproutTheme.meta)
                        .foregroundStyle(theme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ParentAccessLink("再创作一本", systemImage: "plus.circle.fill", destination: creation)
                    .font(.subheadline.bold())
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(SproutTheme.hex(0x63419E), in: Capsule())
                    .fixedSize()
            }
            if !ProductScope.current.localPreview {
                Divider()
                ParentAccessLink("找回云端作品与创作进度", systemImage: "icloud.and.arrow.down") {
                    ReadAlongStudioView(store: store, libraryFirst: true)
                }
                .font(.subheadline.bold())
                .frame(minHeight: 44)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.lavender.opacity(0.55), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(theme.ai.opacity(0.2)))
    }

    private var hasFilters: Bool {
        age != .all || voice != .all || (isExistingCatalog && chosenTopic != nil)
    }

    private var filterBar: some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        return layout {
            tabs
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { expandedFilters.toggle() }
            } label: {
                Label(expandedFilters ? "收起" : (hasFilters ? "已筛选" : "筛选"), systemImage: "slider.horizontal.3")
                    .font(.subheadline.bold()).foregroundStyle(theme.accent)
                    .padding(.horizontal, 8).frame(minHeight: 44)
                    .background(hasFilters ? theme.mint : Color.clear, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint("按年龄、声音或主题筛选")
        }
    }

    private var sourceTabs: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { sourceButtons(fitLabel: true) }
            VStack(spacing: 8) { sourceButtons(fitLabel: false) }
        }
        .accessibilityElement(children: .contain)
        .padding(4)
        .background(theme.secondarySurface, in: RoundedRectangle(cornerRadius: 22))
        .accessibilityLabel("绘本来源")
    }

    @ViewBuilder private func sourceButtons(fitLabel: Bool) -> some View {
        ForEach(Source.allCases) { item in
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    source = item
                }
            } label: {
                Label(item.rawValue, systemImage: item.icon)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: fitLabel, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .padding(.horizontal, 10)
                    .foregroundStyle(item == source ? Color.white : theme.secondary)
                    .background(item == source ? theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 18))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(item == source ? .isSelected : [])
        }
    }

    private var tabs: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { languageButtons(fitLabel: true) }
            VStack(spacing: 8) { languageButtons(fitLabel: false) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("绘本语言")
    }

    @ViewBuilder private func languageButtons(fitLabel: Bool) -> some View {
        ForEach(ReadAlongLanguageRange.allCases) { item in
            let title = item == .all ? "全部" : item.title
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    selectedLanguage = item
                }
                SproutFeedback.shared.say(title, theme: theme)
            } label: {
                Text(title).font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: fitLabel, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, 7)
                    .foregroundStyle(item == language ? theme.ink : theme.secondary)
                    .background(item == language ? theme.homeAction : Color.clear, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(item == language ? .isSelected : [])
        }
    }

    private var catalogTrialNotice: some View {
        HStack(spacing: 10) {
            SproutMascot(pose: .point, size: 58)
            VStack(alignment: .leading, spacing: 2) {
                Text(ReadAlongCatalogAccess.previewMessage).font(SproutTheme.meta)
                ParentAccessLink("家长使用 Apple 登录", systemImage: "person.crop.circle.fill", sheetTheme: theme) {
                    FamilySignInView()
                }.font(.subheadline.bold()).frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(theme.cream, in: RoundedRectangle(cornerRadius: 20))
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isExistingCatalog {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ReadAlongChip(title: "全部主题", icon: "books.vertical", selected: chosenTopic == nil) {
                            chosenTopic = nil
                        }
                        ForEach(ReadAlongTopic.allCases) { value in
                            ReadAlongChip(title: value.title, icon: value.icon, selected: chosenTopic == value) {
                                chosenTopic = value
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(ReadAlongAgeFilter.allCases) { value in
                        ReadAlongChip(title: value.title, icon: "face.smiling.fill", selected: age == value) { age = value }
                    }
                }
            }.scrollIndicators(.hidden)
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    voiceChip("全部声音", filter: .all)
                    ForEach(editions.voices) { family in
                        voiceChip(family.title, filter: .family(family.voiceId))
                    }
                    voiceChip("设备旁白", filter: .device)
                }
            }.scrollIndicators(.hidden)
        }
    }

    private func voiceChip(_ title: String, filter: ReadAlongVoiceFilter) -> some View {
        ReadAlongChip(title: title, icon: "waveform.circle.fill", selected: voice == filter) {
            voice = filter
            SproutFeedback.shared.say(title, theme: theme)
        }
    }

    private var bookGrid: some View {
        let candidates = filtered
        let matches = isExistingCatalog
            ? ReadAlongBook.shelf.compactMap { entry in candidates.first { ReadAlongBook.shelfVersion(for: $0.versionID) == entry.versionID } }
            : candidates
        let visits = store.visits.filter {
            $0.profileID == store.family?.profileID && $0.remoteScope == nil && $0.finishedAt == nil &&
                ($0.page > 0 || $0.position > 0)
        }
        let plan = ReadAlongShelfPlan(visible: matches.map(\.versionID), unfinished: visits.map(\.versionID),
                                      daily: isExistingCatalog ? recommendation : nil)
        let size: GridItem.Size = typeSize >= .xxLarge ? .flexible() : .adaptive(minimum: 142)
        return LazyVGrid(columns: [GridItem(size, spacing: 12, alignment: .top)], spacing: 16) {
            ForEach(plan.order, id: \.self) { version in
                if let book = matches.first(where: { $0.versionID == version }) {
                    tile(book, badge: plan.badges[version])
                }
            }
        }
    }

    private func tile(_ book: LibraryBook, badge: ReadAlongShelfPlan.Badge?) -> some View {
        let items = editions.byBook[book.versionID, default: []]
        let selected: String?
        if case let .family(id) = voice {
            selected = items.first { $0.voiceIds?.contains(id) == true }?.editionId
        } else { selected = nil }
        return ReadAlongHomeTile(store: store, book: book, editions: items, edition: selected, deviceOnly: voice == .device, badge: badge)
    }

    @ViewBuilder private var empty: some View {
        if voice != .all {
            SproutMessage(text: "这里还没有这个声音的绘本。")
            if let book = shelfBooks.first {
                NavigationLink {
                    LibraryReaderView(store: store, book: book, autoplay: true, deviceOnly: true)
                } label: { Label("用设备声听也很好", systemImage: "play.fill") }.buttonStyle(ReadAlongJelly())
            }
            Button("清除声音筛选", systemImage: "waveform.circle.fill") { voice = .all }
                .frame(minHeight: 48)
        } else if isExistingCatalog && chosenTopic != nil {
            SproutMessage(text: "这个主题下暂时没有合适的绘本。")
            Button("查看全部主题", systemImage: "books.vertical") { chosenTopic = nil }
                .buttonStyle(ReadAlongJelly())
        } else if age != .all {
            SproutMessage(text: "换个年龄看看，也许有喜欢的故事。")
            Button("看看全部年龄", systemImage: "face.smiling.fill") { age = .all }
                .buttonStyle(ReadAlongJelly())
        } else if isSourceChooser && language != .all {
            SproutMessage(text: "这个语言分类暂时没有绘本。")
            Button("查看全部语言", systemImage: "books.vertical") { selectedLanguage = .all }
                .buttonStyle(ReadAlongJelly())
        } else if isCreatedShelf {
            SproutMessage(text: "还没有已上架的作品。")
            ParentAccessLink("去创作", systemImage: "paintbrush", readAlongTone: .purple, destination: creation)
        } else {
            SproutMessage(text: "这里等着你的新故事。")
            ParentAccessLink("编一本我的故事", systemImage: "sparkles", readAlongTone: .purple, destination: creation)
        }
    }
}

struct ReadAlongBookDetails: View {
    @ObservedObject var store: LibraryStore
    let book: LibraryBook
    var initialEdition: String? = nil
    var deviceOnly = false
    @State private var picked: UUID?

    private var versions: [LibraryBook] {
        guard ReadAlongBook.shelfVersion(for: book.versionID) == ReadAlongBook.trialVersion else { return [] }
        return [ReadAlongBook.fullRaceVersion, ReadAlongBook.trialVersion].compactMap { version in
            store.books.first { $0.versionID == version }
        }
    }

    var body: some View {
        let options = versions
        let active = options.first { $0.versionID == picked } ?? book
        return ReadAlongDetailsContent(store: store, book: active,
            initialEdition: active.versionID == book.versionID ? initialEdition : nil,
            deviceOnly: deviceOnly, versions: options, picked: $picked)
            .id(active.versionID)
    }
}

private struct ReadAlongDetailsContent: View {
    @ViewBuilder private var seriesLinks: some View {
        let related = store.readAlongBooks.filter {
            !$0.featured && ($0.seriesId ?? $0.id) == (book.seriesId ?? book.id)
        }.sorted { ($0.episodeNo ?? 1) < ($1.episodeNo ?? 1) }
        if !book.featured && (related.count > 1 || book.episodeNo != nil) {
            DisclosureGroup("同系列故事 · 当前第 " + String(book.episodeNo ?? 1) + " 集") {
                ForEach(related.filter { $0.id != book.id }, id: \.versionID) { item in
                    NavigationLink {
                        LibraryReaderView(store: store, book: item)
                    } label: {
                        Text("第 " + String(item.episodeNo ?? 1) + " 集 · " + item.title)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
            }
        }
    }

    @ObservedObject var store: LibraryStore
    let book: LibraryBook
    var initialEdition: String? = nil
    var deviceOnly = false
    let versions: [LibraryBook]
    @Binding var picked: UUID?
    @Environment(\.sproutTheme) private var theme
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var narrations: [FamilyVoiceClient.Narration] = []
    @State private var preview: Task<Void, Never>?
    @State private var audio = FamilyPageAudio()
    @State private var problem: String?
    @State private var defaultEdition: String?
    @State private var hasSelection = false
    @State private var selectedTrack: String?
    #if DEBUG
    @ObservedObject private var previewVoices = PreviewVoicesStore.shared
    #endif

    private var preferred: String? { hasSelection ? defaultEdition : initialEdition }
    private var useDevice: Bool { hasSelection ? defaultEdition == nil : deviceOnly }

    var body: some View {
        if book.cloudOwner != nil && !store.readAlongBooks.contains(where: { $0.versionID == book.versionID }) {
            Text("已移除本机作品或切换账号，请返回书架。")
        } else {
            details
        }
    }

    private var details: some View {
        let action = book.listeningAction(store: store, explicit: preferred, device: useDevice, items: narrations)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if versions.count == 2 {
                    HStack(spacing: 8) {
                        ForEach(versions, id: \.versionID) { item in
                            let full = item.versionID == ReadAlongBook.fullRaceVersion
                            ReadAlongChip(title: full ? "完整版 · 16 页" : "快速版 · 12 页",
                                          icon: full ? "book.fill" : "bolt.fill",
                                          selected: item.versionID == book.versionID) {
                                picked = item.versionID
                            }
                        }
                    }
                }
                ReadAlongCover(book: book, profile: store.family?.profileID, ratio: 4.0 / 3.0)
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                Text(book.title).font(SproutTheme.heading)
                seriesLinks
                if let profile = store.family?.profileID,
                   let look = ReadAlongLocalPreferences(profile: profile).storyOutfit(book.versionID), look.modern {
                    StoryLookRestore(look: look, profile: profile).id(book.versionID)
                }
                if let profile = store.family?.profileID,
                   let refrain = ReadAlongLocalPreferences(profile: profile).storyReadingGuide(for: book.versionID)?.trimmedRefrain {
                    StoryHookHighlightCard(parentHook: nil, refrain: refrain)
                }
                Text("\(book.languageLabel) · \(book.readAlongAge) · \(ReadAlongDuration.label(book, profile: store.family?.profileID, months: store.ageMonths, edition: preferred)) · \(book.pages.count) 页")
                    .font(SproutTheme.meta).foregroundStyle(theme.secondary)
                if let first = book.pages.first {
                    Text(ReadAlongTimeline.sentences(first).first ?? first).font(.subheadline).foregroundStyle(theme.secondary).lineLimit(3)
                }
                narrationControls
                if !action.play { Text(action.note).font(.footnote) }
                NavigationLink {
                    ReadAlongCoReading(store: store, book: book)
                } label: { Label("亲子共读", systemImage: "heart.fill").frame(minHeight: 48) }
                ParentAccessLink("举报绘本", systemImage: "flag.fill") { ReadAlongReportView(book: book.id, version: book.versionID) }
                    .frame(minHeight: 48)
                if let item = ReadAlongBook.title(book.versionID), let code = item.storyCode {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("African Storybook · Global ASP " + code).bold()
                        Text(item.source)
                        Text(code == "0004" ? "保留原插图和真人朗读，校对分句并缩短部分停顿。" : "按录音校对文字和分句，插图与录音保留原作。")
                        Text("CC BY 3.0 · creativecommons.org/licenses/by/3.0/")
                        Text("github.com/global-asp")
                    }.font(SproutTheme.meta).foregroundStyle(theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(16).frame(maxWidth: 580).frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            playButton(action)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .frame(maxWidth: 580).background(theme.background)
        }
        .foregroundStyle(theme.ink)
        .background(theme.background.ignoresSafeArea())
        .tint(theme.accent)
        .fontDesign(.rounded)
        .toolbarBackground(theme.background, for: .navigationBar)
        .navigationTitle("绘本详情")
        .toolbarBackground(theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: client.editionChange) {
            guard !ProductScope.current.localPreview else { return }
            narrations = (try? await client.narrations(for: book.readAlongVoiceBook)) ?? []
        }
        .onAppear { selectedTrack = detailAudio.bookDefault?.voice }
        .onChange(of: client.generation) {
            narrations = []
            selectedTrack = nil
            defaultEdition = nil
            hasSelection = false
            stopPreview()
        }
        .onDisappear(perform: stopPreview)
    }

    private func playButton(_ action: (title: String, note: String, play: Bool)) -> some View {
        // Consent applies only to this explicitly labeled, user-initiated play.
        let temporary = ProductScope.current.localPreview && !action.play &&
            chosenFamily == nil && !detailAudio.available && action.title == "选择旁白"
        let title = temporary ? "播放 · 临时设备朗读" : action.title
        return NavigationLink {
            LibraryReaderView(store: store, book: book, autoplay: action.play || temporary,
                              initialEdition: preferred, deviceOnly: useDevice || temporary,
                              consentToTemporary: temporary)
        } label: {
            Label(title, systemImage: action.play || temporary ? "play.fill" : "headphones")
                .frame(maxWidth: .infinity)
        }.buttonStyle(ReadAlongJelly(tone: .honey))
    }

    private var detailAudio: ListeningAudio { book.routedVoice(months: store.ageMonths).audio }

    private var childTracks: [ReadAlongApprovedAudio.BookDefault] {
        ReadAlongApprovedAudio.BookDefault.editions(version: book.versionID, months: store.ageMonths)
    }

    private var narrationControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("谁来讲故事？", systemImage: "waveform").font(SproutTheme.bookTitle)
            if childTracks.isEmpty {
                narrationRow(detailAudio.available ? detailAudio.title : "临时设备朗读", narration: nil)
                if book.isOriginalReadAlong {
                    Text((store.ageMonths ?? 24) < 24 ? "未满两岁，暂不提供童声。" : "这本书还没有百炼童声。")
                        .font(.footnote).foregroundStyle(theme.secondary)
                }
            } else {
                ForEach(childTracks, id: \.voice) { track in
                    voiceRow(track.label, selected: chosenFamily == nil && (selectedTrack ?? detailAudio.bookDefault?.voice) == track.voice && !usingDemo,
                             choose: { selectTrack(track.voice) }, listen: { playPreview(nil, track: track) })
                }
            }
            #if DEBUG
            if ProductScope.current.localPreview {
                ForEach(previewVoices.cast.roles, id: \.self) { key in
                    if let role = VoiceRelation(rawValue: key) {
                        voiceRow(role.label + " · 设备示例", selected: previewVoices.role(for: book.versionID) == role,
                                 choose: { selectTrack(nil, demo: key) }, listen: { playPreview(nil, demo: role) })
                    }
                }
            }
            #endif
            ForEach(narrations) { narration in narrationRow(narration.label, narration: narration) }
            ParentAccessLink(ProductScope.current.localPreview ? "管理家人示例音色" : "用我的声音生成", systemImage: "person.2.fill") {
                BookAudioSetup(book: book.readAlongVoiceBook)
            }.font(.subheadline.bold()).frame(minHeight: 44)
            if let problem { SproutMessage(text: problem) }
        }.padding(14).modifier(SproutCard())
    }

    private var chosenFamily: String? {
        if useDevice { return nil }
        if let preferred { return preferred }
        if let visit = store.visits.first(where: { $0.profileID == store.family?.profileID &&
            $0.versionID == book.versionID && $0.remoteScope == nil && $0.finishedAt == nil }),
           visit.page > 0 || visit.position > 0 {
            return visit.narrationEdition == "device" ? nil : visit.narrationEdition
        }
        return book.automaticEdition(months: store.ageMonths, items: narrations,
                                     preferred: book.preferredNarration(profile: store.family?.profileID))
            .flatMap { $0 == "device" ? nil : $0 }
    }

    private func voiceRow(_ title: String, selected: Bool, choose: @escaping () -> Void,
                          listen: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Button(action: choose) {
                Label(title, systemImage: selected ? "checkmark.circle.fill" : "circle")
                    .font(.subheadline.bold()).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .contentShape(Rectangle())
            }.accessibilityAddTraits(selected ? .isSelected : [])
            Button("试听", systemImage: "play.circle.fill", action: listen)
                .font(.subheadline.bold()).frame(minHeight: 48).accessibilityLabel("试听" + title)
        }.buttonStyle(.plain).padding(.horizontal, 12)
            .background(selected ? theme.selectionSurface : theme.background, in: RoundedRectangle(cornerRadius: 16))
    }

    private func selectTrack(_ voice: String?, demo: String? = nil, family: String? = nil) {
        stopPreview()
        problem = nil
        var settings = NarratorSettings.load(owner: client.narrationCacheScope)
        settings.pickTrack(voice, version: book.versionID)
        settings.save(owner: client.narrationCacheScope)
        #if DEBUG
        if ProductScope.current.localPreview { previewVoices.select(demo, for: book.versionID) }
        #endif
        defaultEdition = family
        hasSelection = true
        if let profile = store.family?.profileID {
            ReadAlongLocalPreferences(profile: profile).setNarration(family ?? "device", for: book.versionID)
        }
        selectedTrack = voice
    }

    private func narrationRow(_ label: String, narration: FamilyVoiceClient.Narration?) -> some View {
        voiceRow(label, selected: chosenFamily == narration?.editionId && !usingDemo,
                 choose: { selectTrack(nil, family: narration?.editionId) }, listen: { playPreview(narration) })
    }

    private var usingDemo: Bool {
        #if DEBUG
        if ProductScope.current.localPreview { return previewVoices.role(for: book.versionID) != nil }
        #endif
        return false
    }

    private func stopPreview() { preview?.cancel(); preview = nil; audio.stop(); SproutFeedback.shared.stopPrompt() }

    private func playPreview(_ narration: FamilyVoiceClient.Narration?,
                             track: ReadAlongApprovedAudio.BookDefault? = nil, demo: VoiceRelation? = nil) {
        problem = nil
        stopPreview()
        preview = Task {
            do {
                let url: URL?
                if let narration {
                    try await client.prepareCachedEdition(narration, for: book.readAlongVoiceBook)
                    url = client.cachedPage(edition: narration.editionId, page: 1)
                } else if let track {
                    url = track.tracks.first?.0
                } else if demo == nil, let approved = detailAudio.track(page: 0) {
                    url = approved.0
                } else if demo == nil && detailAudio.available {
                    throw VoiceFailure("这段旁白无法读取，请在播放页重新选择。")
                } else if let text = book.pages.first {
                    var voice = ReadAlongDeviceAudio.temporaryVoice(locale: book.language, version: book.versionID)
                    #if DEBUG
                    if let demo { voice = previewVoices.speechID(for: demo, locale: book.language) }
                    #endif
                    let speaker = DevicePageNarrator()
                    let stop = Task {
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        speaker.stop()
                    }
                    defer { stop.cancel() }
                    let speed = UserDefaults.standard.double(forKey: ReadAlongPlaybackRate.key)
                    let rate = ReadAlongTemporarySpeech.liveRate(language: book.language, speed: speed)
                    try await speaker.speak(text, language: book.language, voiceID: voice, rate: rate)
                    return
                } else { url = nil }
                guard let url else { throw VoiceFailure("这段声音暂时还不能试听。") }
                try Task.checkCancellation()
                let stop = Task {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    audio.stop()
                }
                defer { stop.cancel() }
                try await audio.playLocal(url: url, from: 0, prepared: { _ in }, progress: { _ in })
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
}
