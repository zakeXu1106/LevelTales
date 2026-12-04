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
    var readAlongVoiceBook: VoiceBook {
        VoiceBook(id: id, versionID: versionID, title: title, locale: language, ageMonths: minAgeMonths,
                  pages: pages, isTemplate: featured, preferredVoiceID: preferredVoiceID)
    }

    var readAlongAge: String {
        if maxAgeMonths < 36 { return "0–3 岁" }
        if minAgeMonths >= 36 { return "3–6 岁" }
        return "0–6 岁"
    }

    var isOriginalReadAlong: Bool { ReadAlongBook.title(versionID) != nil }
}

@MainActor
enum ReadAlongDuration {
    private static let bundled: [UUID: Double] = Dictionary(uniqueKeysWithValues: ReadAlongBook.bundled.map { book in
        (book.versionID, book.pages.reduce(0) { value, page in
            value + (page.duration ?? seconds(ReadAlongBook.media(page.audio)))
        })
    })

    private static func seconds(_ url: URL?) -> Double {
        guard let url else { return 0 }
        return (try? AVAudioPlayer(contentsOf: url).duration) ?? 0
    }

    static func label(_ book: LibraryBook, profile: UUID?, edition: String? = nil) -> String {
        if let edition {
            let files = book.pages.indices.compactMap {
                FamilyVoiceClient.shared.cachedPage(edition: edition, page: $0 + 1)
            }
            if files.count == book.pages.count { return formatted(files.reduce(0) { $0 + seconds($1) }) }
        }
        if let duration = bundled[book.versionID], duration > 0 { return formatted(duration) }
        if let profile {
            let urls = book.pages.indices.compactMap {
                ReadAlongDeviceAudio.track(book: book.id, revision: book.versionID, profile: profile, page: $0)?.0
            }
            if !urls.isEmpty, urls.count == book.pages.count { return formatted(urls.reduce(0) { $0 + seconds($1) }) }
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
    var resume = false
    @Environment(\.sproutTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NavigationLink {
                ReadAlongBookDetails(store: store, book: book, initialEdition: edition, deviceOnly: deviceOnly)
                    .environment(\.sproutTheme, theme)
            } label: {
                cover
            }.buttonStyle(.plain).accessibilityLabel("查看\(book.title)")
            Text(book.title).font(SproutTheme.bookTitle).lineLimit(1)
            Text("\(book.readAlongAge) · \(book.pages.count) 页").font(SproutTheme.meta).foregroundStyle(theme.secondary)
            HStack(spacing: 3) {
                Text(ReadAlongDuration.label(book, profile: store.family?.profileID)).font(SproutTheme.meta)
                if book.source.hasPrefix("本机家庭创作") {
                    Text("我的故事").font(.caption2.bold()).foregroundStyle(theme.ai)
                }
            }.foregroundStyle(theme.secondary)
            progress
            NavigationLink {
                LibraryReaderView(store: store, book: book, autoplay: true, initialEdition: edition, deviceOnly: deviceOnly)
            } label: {
                Label(resume ? "继续听" : "播放", systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(ReadAlongJelly(compact: true))
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SproutCard(radius: SproutTheme.Radius.book))
    }

    private var cover: some View {
        ReadAlongCover(book: book, profile: store.family?.profileID)
            .overlay(alignment: .topLeading) {
                let language = ReadAlongLanguage(locale: book.language)
                Text(language.badge).font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 4)
                    .foregroundStyle(SproutTheme.day.ink)
                    .background(language == .chinese ? theme.chinese : theme.english, in: Capsule())
                    .padding(4)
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
                if resume, visit != nil {
                    let fraction = localProgress
                    ZStack {
                        Circle().fill(theme.card)
                        Circle().trim(from: 0, to: fraction).stroke(theme.green, lineWidth: 3).rotationEffect(.degrees(-90))
                        Text("\(Int(fraction * 100))%").font(.system(size: 8).bold())
                    }.frame(width: 30, height: 30).padding(5)
                }
            }
    }

    private var visit: ReadingVisit? {
        store.visits.first { $0.profileID == store.family?.profileID && $0.remoteScope == nil && $0.versionID == book.versionID }
    }

    private var localProgress: Double {
        guard let profile = store.family?.profileID else { return 0 }
        return ReadAlongLocalPreferences(profile: profile).activity.progress(
            book: book.id, revision: book.versionID, pageCount: book.pages.count)
    }

    @ViewBuilder private var progress: some View {
        if localProgress >= 0.95 {
            Image(systemName: "star.fill").font(.caption).foregroundStyle(theme.star).accessibilityLabel("听完了")
        } else if localProgress > 0 {
            GeometryReader { geometry in
                let fraction = localProgress
                Capsule().fill(theme.outline)
                    .overlay(alignment: .leading) { Capsule().fill(theme.green).frame(width: geometry.size.width * fraction) }
            }.frame(height: 4).accessibilityHidden(true)
        }
    }
}

struct ReadAlongShelf<Creation: View>: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var editions: ReadAlongEditions
    var entryLanguage: ReadAlongLanguage?
    var topic: ReadAlongTopic?
    var favoritesOnly = false
    var recommendation: UUID?
    @ViewBuilder let creation: () -> Creation
    @Environment(\.sproutTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("readAlong.lastLanguage") private var rememberedLanguage = ReadAlongLanguage.chinese.rawValue
    @State private var age: ReadAlongAgeFilter = .all
    @State private var voice: ReadAlongVoiceFilter = .all
    @State private var selectedLanguage: ReadAlongLanguage?
    @State private var configured = false

    private var language: ReadAlongLanguage {
        selectedLanguage ?? entryLanguage ?? ReadAlongLanguage(rawValue: rememberedLanguage) ?? .chinese
    }
    private var languageTabs: Bool { topic == nil && !favoritesOnly }
    private var filtered: [LibraryBook] {
        store.readAlongBooks.filter { book in
            if languageTabs && ReadAlongLanguage(locale: book.language) != language { return false }
            if favoritesOnly && book.shelvedAt == nil { return false }
            if let topic, ReadAlongTopic(category: book.category) != topic { return false }
            let ids = editions.byBook[book.versionID, default: []].flatMap { $0.voiceIds ?? [] }
            let equipped = ReadAlongBook.title(book.versionID) != nil ||
                store.family.map { profile in
                    !book.pages.isEmpty && book.pages.indices.allSatisfy {
                        ReadAlongDeviceAudio.track(book: book.id, revision: book.versionID, profile: profile.profileID, page: $0) != nil
                    }
                } == true
            return age.matches(minimum: book.minAgeMonths, maximum: book.maxAgeMonths) &&
                voice.matches(ids, hasDeviceNarration: equipped)
        }
    }

    private var title: String {
        if favoritesOnly { return "我的书架" }
        if let topic { return topic.title }
        return "绘本馆"
    }

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 18) {
                if languageTabs { tabs }
                filters
                if filtered.isEmpty { empty }
                else {
                    if languageTabs {
                        sections
                    }
                    Text("全部书籍 · \(filtered.count) 本").font(SproutTheme.heading).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], spacing: 12) {
                        ForEach(filtered, id: \.versionID) { tile($0) }
                    }
                }
            }.padding(16).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .foregroundStyle(theme.ink)
        .background(theme.background.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onAppear {
            guard !configured else { return }
            configured = true
            if languageTabs { age = .init(months: store.ageMonths) }
            if let entryLanguage { rememberedLanguage = entryLanguage.rawValue }
        }
    }

    private var tabs: some View {
        HStack(spacing: 12) {
            ForEach(ReadAlongLanguage.allCases) { item in
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        selectedLanguage = item
                        rememberedLanguage = item.rawValue
                    }
                    SproutFeedback.shared.say(item.title, locale: item.rawValue, theme: theme)
                } label: {
                    Label(item.title, systemImage: "book.fill").font(SproutTheme.bookTitle)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background((item == .chinese ? theme.chinese : theme.english).opacity(item == language ? 0.45 : 0.13), in: Capsule())
                }.buttonStyle(.plain).accessibilityAddTraits(item == language ? .isSelected : [])
            }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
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

    private var sections: some View {
        Group {
            let continuing = filtered.filter { book in
                store.visits.contains { visit in
                    visit.versionID == book.versionID && visit.profileID == store.family?.profileID &&
                        visit.remoteScope == nil && visit.finishedAt == nil && (visit.page > 0 || visit.position > 0)
                }
            }
            row("继续收听", icon: "play.circle.fill", continuing)
            if let recommendation, let selected = filtered.first(where: { $0.versionID == recommendation }) {
                row("每日一本", icon: "sun.max.fill", [selected])
            }
            ForEach(ReadAlongTopic.allCases) { topic in
                row(topic.title, icon: topic.icon, filtered.filter { ReadAlongTopic(category: $0.category) == topic })
            }
        }
    }

    @ViewBuilder private func row(_ title: String, icon: String, _ books: [LibraryBook]) -> some View {
        if !books.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: icon).font(SproutTheme.heading).accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(books, id: \.versionID) { book in tile(book).frame(width: 155) }
                    }.padding(.vertical, 4)
                }.scrollIndicators(.hidden)
            }
        }
    }

    private func tile(_ book: LibraryBook) -> some View {
        let items = editions.byBook[book.versionID, default: []]
        let selected: String?
        if case let .family(id) = voice {
            selected = items.first { $0.voiceIds?.contains(id) == true }?.editionId
        } else { selected = nil }
        return ReadAlongHomeTile(store: store, book: book, editions: items, edition: selected, deviceOnly: voice == .device)
    }

    @ViewBuilder private var empty: some View {
        if voice != .all {
            SproutMessage(text: "这里还没有这个声音的绘本。")
            if let book = store.readAlongBooks.first(where: { item in
                (!languageTabs || ReadAlongLanguage(locale: item.language) == language) &&
                    (!favoritesOnly || item.shelvedAt != nil) &&
                    (topic == nil || ReadAlongTopic(category: item.category) == topic)
            }) {
                NavigationLink {
                    LibraryReaderView(store: store, book: book, autoplay: true, deviceOnly: true)
                } label: { Label("用设备声听也很好", systemImage: "play.fill") }.buttonStyle(ReadAlongJelly())
            }
            Button("查看全部声音", systemImage: "waveform.circle.fill") { voice = .all }
                .frame(minHeight: 48)
        } else if age != .all {
            SproutMessage(text: "换个年龄看看，也许有喜欢的故事。")
            Button("看看全部年龄", systemImage: "face.smiling.fill") { age = .all }
                .buttonStyle(ReadAlongJelly())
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
    @Environment(\.sproutTheme) private var theme
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var narrations: [FamilyVoiceClient.Narration] = []
    @State private var preview: Task<Void, Never>?
    @State private var audio = FamilyPageAudio()
    @State private var problem: String?
    @State private var defaultEdition: String?
    @State private var hasSelection = false

    private var preferred: String? { hasSelection ? defaultEdition : initialEdition }
    private var useDevice: Bool { hasSelection ? defaultEdition == nil : deviceOnly }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ReadAlongCover(book: book, profile: store.family?.profileID)
                Text(book.title).font(SproutTheme.heading)
                Text("\(book.languageLabel) · \(book.readAlongAge) · \(ReadAlongDuration.label(book, profile: store.family?.profileID, edition: preferred)) · \(book.pages.count) 页")
                    .font(SproutTheme.meta).foregroundStyle(theme.secondary)
                if let first = book.pages.first {
                    Text(ReadAlongTimeline.sentences(first).first ?? first).font(.subheadline).foregroundStyle(theme.secondary)
                }
                NavigationLink {
                    LibraryReaderView(store: store, book: book, autoplay: true, initialEdition: preferred, deviceOnly: useDevice)
                } label: {
                    Label("开始听", systemImage: "play.fill").frame(maxWidth: .infinity)
                }.buttonStyle(ReadAlongJelly())
                NavigationLink {
                    ReadAlongCoReading(store: store, book: book)
                } label: { Label("亲子共读", systemImage: "heart.fill").frame(minHeight: 48) }
                narrationControls
                ParentAccessLink("用我的声音生成", systemImage: "waveform") { BookAudioSetup(book: book.readAlongVoiceBook) }
                    .frame(minHeight: 48)
                ParentAccessLink("举报绘本", systemImage: "flag.fill") { ReadAlongReportView(book: book.id, version: book.versionID) }
                    .frame(minHeight: 48)
                if let problem { SproutMessage(text: problem) }
            }.padding(16).frame(maxWidth: 580).frame(maxWidth: .infinity)
        }
        .foregroundStyle(theme.ink)
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("绘本详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: client.editionChange) {
            narrations = (try? await client.narrations(for: book.readAlongVoiceBook)) ?? []
        }
        .onChange(of: client.generation) { narrations = []; stopPreview() }
        .onDisappear(perform: stopPreview)
    }

    private var narrationControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("旁白版本").font(SproutTheme.heading)
            narrationRow("设备旁白", narration: nil)
            ForEach(narrations) { narration in narrationRow(narration.label, narration: narration) }
        }.padding(12).modifier(SproutCard())
    }

    private func narrationRow(_ label: String, narration: FamilyVoiceClient.Narration?) -> some View {
        ViewThatFits {
            HStack(spacing: 10) { Text(label).font(SproutTheme.bookTitle); Spacer(); narrationActions(narration) }
            VStack(alignment: .leading, spacing: 10) { Text(label).font(SproutTheme.bookTitle); narrationActions(narration) }
        }
    }

    private func narrationActions(_ narration: FamilyVoiceClient.Narration?) -> some View {
        HStack(spacing: 10) {
            Button("试听", systemImage: "play.circle.fill") { playPreview(narration) }.frame(minHeight: 48)
            Button("设为默认", systemImage: "checkmark.circle.fill") {
                guard let profile = store.family?.profileID else { return }
                hasSelection = true
                defaultEdition = narration?.editionId
                ReadAlongLocalPreferences(profile: profile).setNarration(narration?.editionId ?? "device", for: book.versionID)
            }.frame(minHeight: 48)
        }.font(.subheadline.weight(.semibold))
    }

    private func stopPreview() { preview?.cancel(); preview = nil; audio.stop(); SproutFeedback.shared.stopPrompt() }

    private func playPreview(_ narration: FamilyVoiceClient.Narration?) {
        stopPreview()
        preview = Task {
            do {
                let url: URL?
                if let narration {
                    try await client.prepareCachedEdition(narration, for: book.readAlongVoiceBook)
                    url = client.cachedPage(edition: narration.editionId, page: 1)
                } else if let first = ReadAlongBook.title(book.versionID)?.pages.first {
                    url = ReadAlongBook.media(first.audio)
                } else if let profile = store.family?.profileID {
                    try await ReadAlongDeviceAudio().prepare(book: book.id, revision: book.versionID, profile: profile,
                        locale: book.language, pages: book.pages, pageOnly: 0)
                    url = ReadAlongDeviceAudio.track(book: book.id, revision: book.versionID, profile: profile, page: 0)?.0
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
