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

    struct Companion: Equatable {
        let id: String
        let zhName: String
        let enName: String
        let zhOpening: String
        let zhMiddle: String
        let zhClosing: String
        let enOpening: String
        let enMiddle: String
        let enClosing: String

        func name(english: Bool) -> String { english ? enName : zhName }
    }

    static let companions: [Companion] = [
        Companion(
            id: "bunnyPal", zhName: "月光兔", enName: "Moon Bunny",
            zhOpening: "月光兔竖起长耳朵，抱着小月亮跳出来，陪@一起出发。",
            zhMiddle: "月光兔把小月亮举高一点，温柔地替@照亮前路。",
            zhClosing: "月光兔轻轻蹭了蹭@的手背，把今晚的勇气收进月光口袋。",
            enOpening: "Moon Bunny perked up its long ears, hugged a little moon, and hopped beside @. ",
            enMiddle: " Moon Bunny lifted its little moon to light the way for @.",
            enClosing: " Moon Bunny nuzzled @'s hand and tucked tonight's courage into its moon pocket."
        ),
        Companion(
            id: "turtle", zhName: "小乌龟", enName: "Little Turtle",
            zhOpening: "小乌龟背着小花壳慢慢爬过来，点点头说：“别着急，我陪@一步一步来。”",
            zhMiddle: "小乌龟拍拍花朵壳，稳稳当当地给@打气。",
            zhClosing: "小乌龟探出小脑袋朝@笑，慢慢走也能走到终点。",
            enOpening: "Little Turtle ambled over with its flower shell. 'No rush, @, one step at a time.' ",
            enMiddle: " Little Turtle tapped its flower shell to cheer @ on.",
            enClosing: " Little Turtle smiled at @: slow and steady gets you there."
        ),
        Companion(
            id: "bear", zhName: "勇气小熊", enName: "Brave Bear",
            zhOpening: "勇气小熊整了整红领结，张开毛茸茸的胳膊给@一个大拥抱。",
            zhMiddle: "勇气小熊紧紧拉住@的衣角，小声说：“我们一起试试看！”",
            zhClosing: "勇气小熊高兴地和@击了个掌，红领结晃呀晃。",
            enOpening: "Brave Bear straightened its red bow and gave @ a big fuzzy hug. ",
            enMiddle: " Brave Bear held onto @'s sleeve and whispered, 'Let's try together!'",
            enClosing: " Brave Bear gave @ a proud high-five as its red bow bobbed."
        ),
        Companion(
            id: "bird", zhName: "小黄鸟", enName: "Little Chick",
            zhOpening: "小黄鸟扑棱着翅膀落在@肩头，叽叽喳喳唱起加油歌。",
            zhMiddle: "小黄鸟在半空转了个小圈，叽叽叫着提醒@别害怕。",
            zhClosing: "小黄鸟啾啾唱完最后一节，轻轻蹭了蹭@的脸颊。",
            enOpening: "Little Chick fluttered onto @'s shoulder and chirped a cheerful song. ",
            enMiddle: " Little Chick twirled in the air and chirped a bright reminder for @.",
            enClosing: " Little Chick sang one last happy chirp and brushed @'s cheek."
        )
    ]

    static func companion(for id: String?, variant: Int = 0) -> Companion {
        let start = id.flatMap { target in companions.firstIndex { $0.id == target } } ?? 0
        let offset = max(0, variant)
        return companions[(start + offset) % companions.count]
    }

    static func interestDetail(for interest: String, hero: String, english: Bool) -> String {
        switch interest {
        case "恐龙":
            return english
                ? " \(hero) brought along a favorite little dinosaur toy to share the adventure."
                : "\(hero)还带着最喜欢的恐龙小玩具，一路上和它说说悄悄话。"
        case "太空":
            return english
                ? " \(hero) held a tiny space rocket toy, ready to zoom among the stars."
                : "\(hero)轻轻摸了摸手里的小火箭玩具，假装正准备飞向闪亮的太空。"
        case "火车":
            return english
                ? " \(hero) rolled a favorite toy train along, humming a cheerful choo-choo tune."
                : "\(hero)推着心爱的小火车玩具，呜呜地给接下来的旅程配音。"
        case "动物":
            return english
                ? " \(hero) carried a favorite animal picture book to spot friendly critters along the way."
                : "\(hero)抱着一本小动物绘本，一路数着书里可爱的小家伙。"
        case "海洋":
            return english
                ? " \(hero) held a smooth ocean seashell, listening for gentle waves."
                : "\(hero)把一枚圆溜溜的小贝壳握在手心，好像听见了温柔的海洋波浪声。"
        case "魔法":
            return english
                ? " \(hero) waved a little magic wand, sure that something wonderful was about to happen."
                : "\(hero)晃了晃手里的小魔法棒，觉得今天一定会发生奇妙的好事。"
        case "森林":
            return english
                ? " \(hero) tucked a pretty forest leaf into a pocket like a tiny woodland treasure."
                : "\(hero)捡起一片好看的小树叶当书签，想象自己正走进安静的森林。"
        case "彩虹":
            return english
                ? " \(hero) spun a bright rainbow pinwheel that twirled happily in the breeze."
                : "\(hero)摇了摇手里的小彩虹风车，七彩的小叶片转得开心极了。"
        default:
            return english
                ? " \(hero) brought along a favorite little toy for the adventure."
                : "\(hero)还带上了自己最喜欢的\(interest)小玩具，准备一起玩。"
        }
    }

    let source: ReadAlongBook
    let pages: [Page]
    let companion: Companion
    var ideaIndex = 0
    var partnerIndex = 0

    init(scenario: FamilyScenario, english: Bool, portrait: Int, count: Int = 8, variant: Int = 0,
         companionID: String? = nil, interests: [String] = [], series: UUID? = nil, episode: Int? = nil) {
        let setting = ["trip", "sleep"].contains(scenario.id) ? "night" : (scenario.id == "school" ? "forest" : "room")
        let art = "Cottage/" + setting + ".jpg"
        let hero = CottageWardrobe(portrait: portrait).heroName(english: english)
        let selectedCompanion = Self.companion(for: companionID, variant: variant)
        self.companion = selectedCompanion

        var lines = (english ? scenario.english : scenario.chinese).map {
            $0.replacingOccurrences(of: "@", with: hero)
        }
        let details = (english ? scenario.extraEnglish : scenario.extraChinese).map { $0.replacingOccurrences(of: "@", with: hero) }
        if FamilyScenario.alternativeIdeas.contains(where: { $0.zh == scenario.zh }) {
            for i in lines.indices where count == 8 || (count == 12 && !i.isMultiple(of: 2)) {
                lines[i] += (english ? " " : "") + details[i]
            }
        }
        if let motif = interests.first, lines.indices.contains(1) {
            lines[1] += Self.interestDetail(for: motif, hero: hero, english: english)
        }
        let opening = (english ? selectedCompanion.enOpening : selectedCompanion.zhOpening).replacingOccurrences(of: "@", with: hero)
        let middle = (english ? selectedCompanion.enMiddle : selectedCompanion.zhMiddle).replacingOccurrences(of: "@", with: hero)
        let closing = (english ? selectedCompanion.enClosing : selectedCompanion.zhClosing).replacingOccurrences(of: "@", with: hero)
        lines[0] = opening + lines[0]
        lines[4] += middle
        lines[7] += closing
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
        self.companion = Self.companions[0]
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
                StoryFeatureHeader(action: .family, title: book?.title ?? "今晚，听谁讲故事？",
                                   detail: "本机示例 · 不录音、不上传、不克隆")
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
        .navigationTitle("爸妈的声音")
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
    var suggestedTopic: String? = nil
    @ObservedObject private var voices = PreviewVoicesStore.shared
    @State private var language = ReadAlongLanguage.chinese
    @State private var scenario = ""
    @State private var length = 12
    @State private var interests = [String]()
    @State private var variant = 0
    @State private var idea = 0
    @State private var history = [PreviewStory]()
    @State private var lengthInitialized = false
    @State private var look = CottageWardrobe()
    @State private var prequelID: UUID?
    @State private var story: PreviewStory?
    @State private var previewApprovals = Set<Int>()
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
            if !lengthInitialized { scenario = suggestedTopic ?? "" }
            syncProfilePreferences(resetLength: !lengthInitialized)
            lengthInitialized = true
        }
        .onChange(of: store.family?.profileID) {
            reset()
            prequelID = nil
            syncProfilePreferences(resetLength: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)) { _ in
            syncProfilePreferences()
        }
        .background(palette.background.ignoresSafeArea())
        .foregroundStyle(palette.ink)
        .navigationTitle(stepTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func syncProfilePreferences(resetLength: Bool = false) {
        guard story == nil else { return }
        if let profile = store.family?.profileID {
            let prefs = ReadAlongLocalPreferences(profile: profile)
            look = prefs.outfit
            interests = prefs.storyInterests
        }
        if resetLength {
            length = FamilyLength.suggested(months: store.ageMonths)
        }
    }

    private func choose(_ choice: FamilyScenario) {
        if let story {
            history.insert(story, at: 0)
            history = Array(history.prefix(5))
        }
        let prequel = previousBooks.first(where: { $0.id == prequelID })
        let ideas = choice.ideas
        story = PreviewStory(scenario: ideas[idea % ideas.count], english: language == .english, portrait: look.portrait,
                             count: length, variant: variant, companionID: look.worn["伙伴"], interests: interests,
                             series: prequel.map { $0.seriesId ?? $0.id }, episode: prequel.map { ($0.episodeNo ?? 1) + 1 })
        story?.ideaIndex = idea
        story?.partnerIndex = variant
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
            StoryFeatureHeader(action: .create, title: "今天，宝贝遇到了什么？",
                               detail: "选一件小事，让宝贝走进故事里。")

            VStack(alignment: .leading, spacing: 10) {
                optionRow("语言") {
                    option("中文", selected: language == .chinese) { language = .chinese }
                    option("English", selected: language == .english) { language = .english }
                }
            }.padding(12).modifier(SproutCard())

            StoryProfileSummary(look: dressed, interests: interests)
            FamilyChoices(selection: $scenario, english: language == .english)
            StoryIdeaPicker(topic: scenario, english: language == .english, index: $idea)
            if !previousBooks.isEmpty {
                Picker("续集体验", selection: $prequelID) {
                    Text("独立故事").tag(nil as UUID?)
                    ForEach(previousBooks, id: \.versionID) { book in
                        Text(book.title + " · 第 " + String(book.episodeNo ?? 1) + " 集").tag(Optional(book.id))
                    }
                }
            }
            FamilyFormatPicker(pages: $length, showDuration: false)
            Label("本机体验 · 本地模板与角色示意图，不调用 AI 或扣额度", systemImage: "leaf.fill")
                .font(SproutTheme.meta).foregroundStyle(palette.secondary)
            OutlineThemePicker(selection: $scenario, english: language == .english)
            if let choice = FamilyScenario.all.first(where: { $0.id == scenario }) {
                if store.family?.profileID != nil {
                    Button("先看故事大纲") {
                        choose(choice)
                    }.buttonStyle(ReadAlongJelly(tone: .honey))
                } else {
                    Text("暂时无法读取家庭档案，请返回首页后重试。")
                }
            }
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
            HStack(spacing: 12) {
                CottageAvatar(outfit: dressed).frame(width: 68, height: 68)
                VStack(alignment: .leading, spacing: 4) {
                    Text("主角：\(look.heroName(english: language == .english))")
                        .font(.subheadline.bold())
                    Text("出场伙伴：\(draft.companion.name(english: language == .english)) · 本机示意沿用当前穿搭")
                        .font(.footnote).foregroundStyle(palette.secondary)
                }
                Spacer()
            }
            .padding(12)
            .modifier(SproutCard())
            Text(reviewing ? "确认后会加入本机体验书架。" : "共 \(length) 页 · 本地情节演示，下一步选择声音。")
                .font(SproutTheme.meta).foregroundStyle(palette.secondary)
            if !reviewing, let choice = FamilyScenario.all.first(where: { $0.id == scenario }) {
                HStack {
                    Button("换个故事创意") {
                        idea = (idea + 1) % choice.ideas.count
                        choose(choice)
                    }
                    Button("换个伙伴") {
                        variant = (variant + 1) % PreviewStory.companions.count
                        choose(choice)
                    }
                }.buttonStyle(.bordered)
                if !history.isEmpty {
                    Menu("找回之前的大纲") {
                        ForEach(history.indices, id: \.self) { i in
                            Button(history[i].companion.name(english: language == .english) + " · " + (history[i].pages.first?.text ?? "之前的故事")) {
                                let old = history.remove(at: i)
                                history.insert(draft, at: 0)
                                idea = old.ideaIndex
                                variant = old.partnerIndex
                                story = old
                            }
                        }
                    }
                }
            }
            if reviewing {
                Text("本机示例 · 已确认 \(previewApprovals.count) / \(draft.pages.count) 页").font(.headline)
                ForEach(draft.pages.indices, id: \.self) { index in
                    pageCard(draft.pages[index], index: index)
                }
            } else {
                StoryOutlineSummary(pages: draft.pages.map(\.outline))
                DisclosureGroup("查看完整大纲") {
                    ForEach(draft.pages.indices, id: \.self) { index in
                        pageCard(draft.pages[index], index: index)
                    }
                }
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
                if reviewing { publish(draft) } else { previewApprovals = []; reviewing = true }
            } label: {
                Text(reviewing ? "确认加入我的绘本" : "查看插画和全文").frame(maxWidth: .infinity)
            }.buttonStyle(ReadAlongJelly(tone: .honey))
            .disabled(reviewing && previewApprovals.count != draft.pages.count)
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
                    previewApprovals.remove(index)
                    if !shortPages.insert(index).inserted { shortPages.remove(index) }
                }.frame(minHeight: 44).foregroundStyle(palette.accent)
            }
            if reviewing {
                Toggle("已检查本页内容", isOn: Binding(
                    get: { previewApprovals.contains(index) },
                    set: { if $0 { previewApprovals.insert(index) } else { previewApprovals.remove(index) } }
                ))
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
        idea = 0
        syncProfilePreferences()
        shortPages = []
        reviewing = false
        message = nil
        narrator = ""
    }

    private var dressed: CottageWardrobe {
        var outfit = look.forStory(scenario, automatic: false)
        if let companion = story?.companion.id {
            outfit.worn["伙伴"] = companion
        }
        return outfit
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
