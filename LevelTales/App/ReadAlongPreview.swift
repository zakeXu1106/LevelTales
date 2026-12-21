#if DEBUG
import Foundation

/// Only bundled, reviewed sentences and illustrations can reach the preview shelf.
struct PreviewStory {
    static let classics = ReadAlongBook.shelf

    struct Page {
        let outline: String
        let text: String
        let art: String
    }

    let source: ReadAlongBook
    let pages: [Page]

    init(scenario: FamilyScenario, english: Bool, portrait: Int, count: Int = 8, variant: Int = 0, interests: [String] = [], series: UUID? = nil, episode: Int? = nil) {
        let setting = ["trip", "sleep"].contains(scenario.id) ? "night" : (scenario.id == "school" ? "forest" : "room")
        let art = "Cottage/" + setting + ".jpg"

        var lines = (english ? scenario.english : scenario.chinese).map {
            $0.replacingOccurrences(of: "@", with: english ? "Sunny" : "小芽")
        }
        let pals = english ? ["Bear","Fox","Panda","Rabbit","Otter","Puppy"] : ["小熊","狐狸","熊猫","兔子","海獭","小狗"]
        let pal = pals[variant % pals.count]
        let motif = interests.first ?? "森林"
        let subject = english ? ["恐龙":"dinosaurs","太空":"space","火车":"trains","动物":"animals","海洋":"oceans","魔法":"magic","森林":"forests","彩虹":"rainbows"][motif] ?? "forests" : motif
        let details = english ? scenario.extraEnglish : scenario.extraChinese
        if !interests.isEmpty {
            lines[0] += english ? " A sticker showed " + subject + "." : "衣角贴着一张" + subject + "贴纸。"
        }
        if variant > 0 {
            lines[0] = (english ? pal + " peeked from a picture book. " : pal + "从故事书里探出头。") + lines[0]
            lines[4] += english ? " " + pal + " was listening." : pal + "也竖起耳朵听。"
            lines[7] += english ? " " + pal + " slipped back into the book." : pal + "轻轻合上了书。"
        }
        if series != nil {
            lines[0] = (english ? "The next morning, a new adventure began. " : "第二天，又有了新故事。") + lines[0]
        }
        lines = lines.enumerated().flatMap { i, line in
            details.indices.contains(i) && (count == 16 || (count == 12 && i.isMultiple(of: 2))) ? [line, details[i]] : [line]
        }
        source = ReadAlongBook(id: UUID(), versionID: UUID(), title: english ? scenario.en : scenario.zh,
            language: english ? "en-US" : "zh-CN", ageBand: "3–6", category: scenario.title, source: "preview",
            reader: nil, storyCode: nil, seriesId: series, episodeNo: episode, voiceId: "preview",
            pages: [], cover: nil, onShelf: false, quickVersionID: nil)
        pages = lines.map { Page(outline: $0, text: $0, art: art) }
    }

    init?(source: ReadAlongBook, count: Int) {
        let lines = source.pages.flatMap { page in page.sentences.map { ($0, page.art) } }
        guard [6, 8, 12].contains(count), count <= lines.count else { return nil }
        self.source = source
        let separator = source.language == "zh-CN" ? "" : " "
        pages = (0..<count).map { index in
            let start = index * lines.count / count
            let end = (index + 1) * lines.count / count
            let text = lines[start..<end].map { $0.0 }.joined(separator: separator)
            return Page(outline: lines[start].0, text: text, art: lines[start].1)
        }
    }
}

/// Demo roles point only to system speech. They are never voice IDs or cloud credentials.
struct PreviewCast: Codable {
    private(set) var roles: [String] = []
    private(set) var selections: [UUID: String] = [:]

    mutating func enable(_ role: String) {
        if !roles.contains(role) { roles.append(role) }
    }

    mutating func select(_ role: String?, for version: UUID) {
        selections[version] = role.flatMap { roles.contains($0) ? $0 : nil }
    }

    mutating func remove(_ role: String) {
        roles.removeAll { $0 == role }
        selections = selections.filter { $0.value != role }
    }
}

#if canImport(SwiftUI)
import Combine
import SwiftUI
import UIKit
import AVFoundation

@MainActor
final class PreviewVoicesStore: ObservableObject {
    static let shared = PreviewVoicesStore()
    private static let key = "preview.speech.roles"
    @Published private(set) var cast: PreviewCast {
        didSet {
            if let data = try? JSONEncoder().encode(cast) { UserDefaults.standard.set(data, forKey: Self.key) }
        }
    }

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.key) ?? Data()
        cast = (try? JSONDecoder().decode(PreviewCast.self, from: data)) ?? PreviewCast()
    }

    func enable(_ role: VoiceRelation) { cast.enable(role.rawValue) }
    func remove(_ role: VoiceRelation) { cast.remove(role.rawValue) }
    func select(_ role: String?, for version: UUID) { cast.select(role, for: version) }

    func role(for version: UUID) -> VoiceRelation? {
        guard let name = cast.selections[version], cast.roles.contains(name) else { return nil }
        return VoiceRelation(rawValue: name)
    }

    func speechID(for role: VoiceRelation, locale: String) -> String? {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter {
            !$0.voiceTraits.contains(.isPersonalVoice) && $0.language.caseInsensitiveCompare(locale) == .orderedSame
        }.sorted { $0.quality.rawValue > $1.quality.rawValue }
        let male = role == .father || role == .grandfather
        return voices.first { $0.gender == (male ? .male : .female) }?.identifier ?? voices.first?.identifier
    }
}

struct PreviewVoices: View {
    var book: VoiceBook? = nil
    @ObservedObject private var voices = PreviewVoicesStore.shared
    @State private var relation = VoiceRelation.mother
    @State private var narrator = DevicePageNarrator()
    @State private var sample: Task<Void, Never>?
    @State private var message: String?
    @Environment(\.scenePhase) private var phase

    private var enabled: Bool { voices.cast.roles.contains(relation.rawValue) }

    @Environment(\.sproutTheme) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    SproutMascot(pose: .holdBook, size: 72)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book?.title ?? "今天听谁讲？").font(SproutTheme.heading)
                        Text("本机示例 · 不录音、不上传、不克隆").font(SproutTheme.meta)
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.selectionSurface, in: RoundedRectangle(cornerRadius: 24))
                Text("选一位家人").font(SproutTheme.bookTitle)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 10)], spacing: 10) {
                    ForEach(VoiceRelation.allCases) { role in
                        roleCard(role)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(relation.label + " · 示例音色").font(SproutTheme.bookTitle)
                        Spacer()
                        Button(sample == nil ? "试听" : "停止", systemImage: sample == nil ? "play.fill" : "stop.fill") {
                            if sample == nil { listen() } else { stop() }
                        }.buttonStyle(ReadAlongJelly(tone: .honey, compact: true))
                    }
                    Text("使用设备已安装的声音，部分角色可能听起来相似。")
                        .font(SproutTheme.meta).foregroundStyle(palette.secondary)
                    if !enabled || book != nil {
                        Button {
                            stop()
                            voices.enable(relation)
                            if let book { voices.select(relation.rawValue, for: book.versionID) }
                            message = book == nil ? "已启用，去绘本详情选择这位家人。" : "已选好，返回绘本后使用临时设备朗读。"
                        } label: {
                            Text(book == nil ? "启用" + relation.label + "的声音" : "让" + relation.label + "讲这本书")
                                .frame(maxWidth: .infinity)
                        }.buttonStyle(ReadAlongJelly())
                    }
                    if enabled {
                        Button("移除" + relation.label + "示例音色", role: .destructive) {
                            stop()
                            voices.remove(relation)
                            message = nil
                        }.frame(minHeight: 44)
                    }
                    if let message { Text(message).font(.footnote) }
                }.padding(16).modifier(SproutCard())
                if let book, let role = voices.role(for: book.versionID) {
                    Button("当前为" + role.label + " · 恢复默认旁白") {
                        stop()
                        voices.select(nil, for: book.versionID)
                        message = nil
                    }.frame(minHeight: 44)
                }
            }.padding(18).frame(maxWidth: 580).frame(maxWidth: .infinity)
        }
        .foregroundStyle(palette.ink)
        .background(palette.background.ignoresSafeArea())
        .navigationTitle("家庭声音")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: relation) { stop(); message = nil }
        .onChange(of: phase) { if phase != .active { stop() } }
        .onDisappear { stop() }
    }

    private func roleCard(_ role: VoiceRelation) -> some View {
        let faces: [VoiceRelation: String] = [.mother: "👩", .father: "👨", .grandmother: "👵", .grandfather: "👴", .other: "😊"]
        let active = voices.cast.roles.contains(role.rawValue)
        return Button { relation = role } label: {
            VStack(spacing: 5) {
                Text(faces[role] ?? "😊").font(.largeTitle)
                Text(role.label).font(.headline)
                Text(active ? "已启用" : "可试听").font(.caption)
            }.frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(relation == role ? palette.selectionSurface : palette.secondarySurface, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(palette.accent, lineWidth: relation == role ? 2 : 0))
        }.buttonStyle(.plain).accessibilityAddTraits(relation == role ? .isSelected : [])
    }

    private func listen() {
        message = nil
        let locale = book?.locale ?? "zh-CN"
        let text = book?.pages.first ?? "小兔打开窗户，月亮正在对它微笑。"
        let voice = voices.speechID(for: relation, locale: locale)
        sample = Task {
            defer { if !Task.isCancelled { sample = nil } }
            do { try await narrator.speak(text, language: locale, voiceID: voice) }
            catch is CancellationError {} catch { message = error.localizedDescription }
        }
    }

    private func stop() {
        sample?.cancel()
        sample = nil
        narrator.stop()
    }
}

struct PreviewStoryStudio: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var voices = PreviewVoicesStore.shared
    @State private var language = ReadAlongLanguage.chinese
    @State private var scenario = ""
    @State private var length = 12
    @State private var interests = [String]()
    @State private var variant = 0
    @State private var history = [PreviewStory]()
    @State private var initialized = false
    @State private var portrait = 0
    @State private var look = CottageWardrobe()
    @State private var confirmedLook = ""
    @State private var automaticOutfit = false
    @State private var prequelID: UUID?
    @State private var story: PreviewStory?
    @State private var reviewing = false
    @State private var shortPages = Set<Int>()
    @State private var narrator = ""
    @State private var message: String?
    @State private var published: UUID?

    @Environment(\.dynamicTypeSize) private var typeSize
    private let palette = SproutTheme.day

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let published, let book = store.readAlongBooks.first(where: { $0.versionID == published }) {
                    finished(book)
                } else if let story {
                    review(story)
                } else {
                    parameters
                }
                if let message { SproutMessage(text: message) }
            }
            .padding(18)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .id(stepTitle)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if let profile = store.family?.profileID {
                look = ReadAlongLocalPreferences(profile: profile).outfit
                portrait = look.portrait
            }
            length = FamilyLength.suggested(months: store.ageMonths)
            interests = UserDefaults.standard.stringArray(forKey: tagKey) ?? []
        }
        .onChange(of: interests) { UserDefaults.standard.set(interests, forKey: tagKey) }
        .background(palette.background.ignoresSafeArea())
        .foregroundStyle(palette.ink)
        .navigationTitle(stepTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var tagKey: String { "preview.interests." + (store.family?.profileID.uuidString ?? "guest") }
    private func choose(_ choice: FamilyScenario) {
        if let story {
            history.insert(story, at: 0)
            history = Array(history.prefix(5))
            variant += 1
        }
        let prequel = previousBooks.first(where: { $0.id == prequelID })
        story = PreviewStory(scenario: choice, english: language == .english, portrait: portrait,
                             count: length, variant: variant, interests: interests,
                             series: prequel.map { $0.seriesId ?? $0.id }, episode: prequel.map { ($0.episodeNo ?? 1) + 1 })
    }

    private var previousBooks: [LibraryBook] {
        store.readAlongBooks.filter { !$0.featured && $0.title.hasSuffix(" · 体验版") }
    }

    private var stepTitle: String {
        if published != nil { return "我的绘本" }
        if story == nil { return "宝贝当主角" }
        return reviewing ? "成品审核" : "故事预览"
    }

    private var parameters: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                SproutMascot(pose: .holdBook, size: typeSize.isAccessibilitySize ? 50 : 76)
                VStack(alignment: .leading, spacing: 5) {
                    Text("今天，宝贝遇到了什么？").font(SproutTheme.heading)
                    Text("选一件小事，听一个暖暖的故事。").font(SproutTheme.meta)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(palette.lavender, in: RoundedRectangle(cornerRadius: 24))

            VStack(alignment: .leading, spacing: 10) {
                optionRow("语言") {
                    option("中文", selected: language == .chinese) { language = .chinese }
                    option("English", selected: language == .english) { language = .english }
                }
            }.padding(12).modifier(SproutCard())

            FamilyChoices(selection: $scenario, portrait: $portrait)
            if let profile = store.family?.profileID {
                StoryLookCard(look: dressed, profile: profile, wardrobe: $look, automatic: $automaticOutfit, confirmation: $confirmedLook)
            }
            if !previousBooks.isEmpty {
                Picker("续集体验", selection: $prequelID) {
                    Text("独立故事").tag(nil as UUID?)
                    ForEach(previousBooks, id: \.versionID) { book in
                        Text(book.title + " · 第 " + String(book.episodeNo ?? 1) + " 集").tag(Optional(book.id))
                    }
                }
            }
            FamilyFormatPicker(pages: $length, interests: $interests)
            Label("本机体验 · 本地模板与角色示意图，不调用 AI 或扣额度", systemImage: "leaf.fill")
                .font(SproutTheme.meta).foregroundStyle(palette.secondary)
            Button("先看故事大纲") {
                guard let choice = FamilyScenario.all.first(where: { $0.id == scenario }) else { return }
                choose(choice)
            }.buttonStyle(ReadAlongJelly(tone: .honey)).disabled(scenario.isEmpty || !lookReady)
            CottageSamples()
        }
    }

    private func optionRow<Choices: View>(_ title: String, @ViewBuilder choices: () -> Choices) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                                  : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(title).font(SproutTheme.meta).foregroundStyle(palette.secondary).fixedSize()
            choices()
        }
    }

    private func option(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(.subheadline, design: .rounded, weight: .bold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? Color.white : palette.ink)
                .background(selected ? palette.accent : palette.secondarySurface, in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func illustration(_ asset: String) -> some View {
        Color.clear.aspectRatio(1.6, contentMode: .fit)
            .overlay {
                if let url = ReadAlongBook.media(asset), let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else { SproutMascot(pose: .holdBook, size: 52) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14)).accessibilityHidden(true)
    }

    private func review(_ draft: PreviewStory) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(draft.source.title).font(SproutTheme.heading)
                Spacer()
                Button(reviewing ? "返回大纲" : "返回选主题") {
                    if reviewing { reviewing = false } else { reset() }
                }.frame(minHeight: 44).foregroundStyle(palette.accent)
            }
            Text(reviewing ? "确认后会加入本机体验书架。" : "共 \(length) 页 · 本地情节演示，下一步选择声音。")
                .font(SproutTheme.meta).foregroundStyle(palette.secondary)
            if !reviewing, let choice = FamilyScenario.all.first(where: { $0.id == scenario }) {
                Button("换一个故事创意") { choose(choice) }.buttonStyle(.bordered)
                if !history.isEmpty {
                    Menu("找回之前的大纲") {
                        ForEach(history.indices, id: \.self) { i in
                            Button(history[i].pages.first?.text ?? "之前的故事") {
                                let old = history.remove(at: i)
                                history.insert(draft, at: 0)
                                story = old
                            }
                        }
                    }
                }
            }
            ForEach(draft.pages.indices, id: \.self) { index in
                pageCard(draft.pages[index], index: index)
            }
            if reviewing {
                Picker("旁白", selection: $narrator) {
                    Text("故事女声 · 试听版").tag("")
                    ForEach(voices.cast.roles, id: \.self) { key in
                        if let role = VoiceRelation(rawValue: key) { Text(role.label + " · 本机示例").tag(key) }
                    }
                }.pickerStyle(.menu).frame(minHeight: 44)
            }
            Button {
                if reviewing { publish(draft) } else { reviewing = true }
            } label: {
                Text(reviewing ? "确认加入我的绘本" : "查看插画和全文").frame(maxWidth: .infinity)
            }.buttonStyle(ReadAlongJelly(tone: .honey))
        }
    }

    private func pageCard(_ page: PreviewStory.Page, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("第 \(index + 1) 页").font(SproutTheme.meta).foregroundStyle(palette.accent)
            if reviewing {
                illustration(page.art).overlay(alignment: index.isMultiple(of: 2) ? .bottomLeading : .bottomTrailing) {
                    CottageAvatar(outfit: dressed).padding(6)
                }
            }
            Text(reviewing && !shortPages.contains(index) ? page.text : page.outline)
            if reviewing && page.text != page.outline {
                Button(shortPages.contains(index) ? "恢复完整文字" : "这一页只读第一句") {
                    if !shortPages.insert(index).inserted { shortPages.remove(index) }
                }.frame(minHeight: 44).foregroundStyle(palette.accent)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).modifier(SproutCard())
    }

    private func finished(_ book: LibraryBook) -> some View {
        VStack(spacing: 18) {
            SproutMascot(pose: .cheer, size: 96)
            Text("已加入我的绘本").font(SproutTheme.heading)
            ReadAlongCover(book: book, profile: store.family?.profileID)
                .clipShape(RoundedRectangle(cornerRadius: 22))
            Text(book.title).font(SproutTheme.bookTitle)
            NavigationLink {
                ReadAlongBookDetails(store: store, book: book)
            } label: {
                Label("打开绘本", systemImage: "book.fill").frame(maxWidth: .infinity)
            }.buttonStyle(ReadAlongJelly(tone: .honey))
            Button("再编一本") { reset() }.frame(minHeight: 44)
        }
    }

    private func reset() {
        published = nil
        story = nil
        history = []
        variant = 0
        shortPages = []
        reviewing = false
        message = nil
        narrator = ""
    }

    private var lookReady: Bool {
        guard let profile = store.family?.profileID else { return false }
        return confirmedLook == dressed.fingerprint || ReadAlongLocalPreferences(profile: profile).confirmed(dressed)
    }

    private var dressed: CottageWardrobe {
        var snapshot = look
        snapshot.portrait = portrait
        return snapshot.forStory(scenario, automatic: automaticOutfit)
    }

    private func publish(_ draft: PreviewStory) {
        guard let profile = store.family?.profileID, published == nil else { return }
        let scope = StoryIllustrationStore.Scope(profile: profile, book: UUID(), version: UUID())
        let source = draft.source
        do {
            for (index, page) in draft.pages.enumerated() {
                guard let url = ReadAlongBook.media(page.art) else { throw LibraryError.invalidBook }
                guard let picture = UIImage(contentsOfFile: url.path) else { throw LibraryError.invalidBook }
                let frame = Image(uiImage: picture).resizable().scaledToFill()
                    .frame(width: 960, height: 640).clipped()
                    .overlay(alignment: index.isMultiple(of: 2) ? .bottomLeading : .bottomTrailing) {
                        CottageAvatar(outfit: dressed).frame(width: 564, height: 564).padding(22)
                    }
                guard let data = ImageRenderer(content: frame).uiImage?.jpegData(compressionQuality: 0.9)
                    else { throw LibraryError.invalidBook }
                try StoryIllustrationStore.saveReadAlong(data, page: index + 1, in: scope)
            }
            let text = draft.pages.enumerated().map { shortPages.contains($0.offset) ? $0.element.outline : $0.element.text }
            try store.publishApproved(bookID: scope.book, versionID: scope.version, title: source.title + " · 体验版",
                                      language: source.language, minAgeMonths: source.ageBand == "0–3" ? 0 : 36,
                                      maxAgeMonths: source.ageBand == "0–3" ? 35 : 71, pages: text,
                                      topic: ReadAlongTopic(category: source.category), seriesId: source.seriesId, episodeNo: source.episodeNo)
            ReadAlongLocalPreferences(profile: profile).remember(dressed, version: scope.version)
            voices.select(narrator, for: scope.version)
            message = nil
            published = scope.version
        } catch {
            try? StoryIllustrationStore.removeReadAlong(in: scope)
            message = "没有保存成功，请重试。"
        }
    }
}

struct PreviewAccessView: View {
    @AppStorage("preview.mockPurchase") private var unlocked = false
    @State private var status = "可在这里模拟购买或恢复。体验书架始终开放。"

    var body: some View {
        Form {
            Section("免登录体验 · 不会扣款") {
                LabeledContent("示例权益", value: unlocked ? "已解锁" : "未解锁")
                Text(status).font(.footnote)
                if unlocked {
                    Button("模拟退款") { unlocked = false; status = "已模拟收回权益。" }
                } else {
                    Button("模拟购买") { unlocked = true; status = "已模拟购买成功。" }
                }
                Button("模拟恢复购买") { status = unlocked ? "已恢复示例权益。" : "已模拟退款，没有可恢复的权益。" }
            }
        }.navigationTitle("购买与恢复")
    }
}
#endif
#endif
