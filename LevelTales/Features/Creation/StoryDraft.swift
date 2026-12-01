import Foundation

enum StoryAgeBand: String, CaseIterable, Codable, Identifiable, Sendable {
    case baby = "0-23"
    case toddler = "24-47"
    case preschool = "48-71"
    case older = "72+"

    var id: Self { self }

    init(months: Int) {
        switch months {
        case ..<24: self = .baby
        case ..<48: self = .toddler
        case ..<72: self = .preschool
        default: self = .older
        }
    }

    var label: String { "\(rawValue) 个月" }

    var minimum: Int {
        switch self {
        case .baby: 0
        case .toddler: 24
        case .preschool: 48
        case .older: 72
        }
    }

    var maximum: Int {
        switch self {
        case .baby: 23
        case .toddler: 47
        case .preschool: 71
        case .older: Int.max
        }
    }

    var wordsPerPage: Int {
        switch self {
        case .baby: 10
        case .toddler: 20
        case .preschool: 35
        case .older: 55
        }
    }

    var charactersPerPage: Int { wordsPerPage * 2 }

    var sentencesPerPage: Int {
        switch self {
        case .baby: 2
        case .toddler: 2
        case .preschool: 3
        case .older: 4
        }
    }

    var writingGuide: String {
        switch self {
        case .baby: "Familiar objects, repetition, gentle rhythm, one simple idea per page for an adult to read aloud."
        case .toddler: "Familiar routines, concrete language, short sentences and reassuring, low-stakes events."
        case .preschool: "Simple cause and effect, warm social situations and concrete actions a preschooler understands."
        case .older: "A clear short plot, approachable vocabulary and supportive age-appropriate problem solving."
        }
    }
}

enum StoryLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case english = "en-US"
    case chinese = "zh-CN"

    var id: Self { self }
    var label: String { self == .english ? "English" : "简体中文" }
}

enum StoryLength: String, CaseIterable, Codable, Identifiable, Sendable {
    case short
    case long

    var id: Self { self }
    var label: String { self == .short ? "简短" : "较长" }

    func pageCount(for age: StoryAgeBand) -> Int {
        let shortCount = age == .older ? 4 : 3
        return shortCount + (self == .long ? 2 : 0)
    }
}

enum StoryCharacter: String, CaseIterable, Codable, Identifiable, Sendable {
    case rabbit
    case bear
    case fox
    case robot

    var id: Self { self }

    var label: String {
        switch self {
        case .rabbit: "小兔"
        case .bear: "小熊"
        case .fox: "小狐狸"
        case .robot: "小机器人"
        }
    }
}

/// A snapshot of one curated learning target. It carries no learner identity or history.
struct StoryLearningFocus: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let title: String
    let guidance: String
    let english: String

    func matches(_ pages: [String]) -> Bool {
        let phrase = english.lowercased().split { !$0.isLetter }.map(String.init)
        guard !phrase.isEmpty else { return false }
        return pages.contains { page in
            let words = page.lowercased().split { !$0.isLetter }.map(String.init)
            guard words.count >= phrase.count else { return false }
            return (0...(words.count - phrase.count)).contains { index in
                words[index..<(index + phrase.count)].elementsEqual(phrase)
            }
        }
    }
}

struct StoryBrief: Codable, Equatable, Sendable {
    var theme = ""
    var age: StoryAgeBand?
    var language: StoryLanguage = .english
    var length: StoryLength = .short
    var character: StoryCharacter = .rabbit
    var learningFocus: StoryLearningFocus?
}

struct StoryText: Codable, Equatable, Sendable {
    var title: String
    var pages: [String]
}

enum StoryOperation: String, Codable, Sendable {
    case outline
    case pages
    case safety

    var label: String {
        switch self {
        case .outline: "正在构思大纲"
        case .pages: "正在撰写和分页"
        case .safety: "正在检查内容"
        }
    }
}

struct StorySafetyStamp: Codable, Equatable, Sendable {
    static let policy = 1

    let versionID: UUID
    let policyVersion: Int
}

enum StoryIllustrationScene: String, Codable, CaseIterable, Identifiable, Sendable {
    case garden, forest, coast, home, meadow, nightSky

    var id: Self { self }

    var label: String {
        switch self {
        case .garden: "花园"
        case .forest: "树林"
        case .coast: "海边"
        case .home: "小屋"
        case .meadow: "草地"
        case .nightSky: "星空"
        }
    }

    var backdrop: String {
        switch self {
        case .garden: "a little garden path with flowers and a blue sky"
        case .forest: "an open woodland path with soft green trees and light"
        case .coast: "a quiet beach, seashells, and calm distant waves"
        case .home: "a cozy reading corner with a window and cushions"
        case .meadow: "a peaceful meadow and rolling hills under soft clouds"
        case .nightSky: "a quiet grassy hill beneath a moon and stars"
        }
    }

    static func suggestion(for page: String) -> Self {
        let normalized = page.lowercased()
        let terms: [(Self, [String])] = [
            (.nightSky, ["moon", "stars", "night", "星星", "月亮", "夜"]),
            (.coast, ["beach", "ocean", "shore", "wave", "海边", "海浪", "贝壳"]),
            (.garden, ["garden", "flower", "seed", "花园", "花", "种子"]),
            (.forest, ["forest", "woods", "tree", "森林", "树林", "树"]),
            (.home, ["home", "window", "room", "kitchen", "家", "屋", "房", "窗"]),
        ]
        return terms.first { pair in pair.1.contains { normalized.contains($0) } }?.0 ?? .meadow
    }
}

struct StoryIllustrationCandidate: Codable, Equatable, Sendable {
    let id: UUID
    let page: Int
    let scene: StoryIllustrationScene
    var reviewed: Bool
}

struct StoryDraft: Codable, Equatable, Sendable {
    let bookID: UUID
    private(set) var versionID = UUID()
    private(set) var revision = 1
    private(set) var brief: StoryBrief
    private(set) var outline = ""
    private(set) var text: StoryText?
    private(set) var safety: StorySafetyStamp?
    private(set) var approvedVersionID: UUID?
    private(set) var illustrations: [StoryIllustrationCandidate]?
    var preferredVoiceID: String?
    var pending: StoryOperation?

    init(age: StoryAgeBand? = nil) {
        bookID = UUID()
        brief = StoryBrief(age: age)
    }

    var hasPassedSafety: Bool {
        safety == StorySafetyStamp(versionID: versionID, policyVersion: StorySafetyStamp.policy)
    }

    var isApproved: Bool { hasPassedSafety && approvedVersionID == versionID }

    mutating func updateBrief(_ value: StoryBrief) {
        guard value != brief else { return }
        revise()
        brief = value
        outline = ""
        text = nil
    }

    mutating func updateOutline(_ value: String) {
        guard value != outline else { return }
        revise()
        outline = value
        text = nil
    }

    mutating func updateText(_ value: StoryText) {
        guard value != text else { return }
        revise()
        text = value
    }

    mutating func recordSafety(for checkedVersion: UUID) {
        guard versionID == checkedVersion, text != nil else { return }
        safety = StorySafetyStamp(versionID: checkedVersion, policyVersion: StorySafetyStamp.policy)
    }

    var canPublishIllustrations: Bool { illustrations?.allSatisfy(\.reviewed) ?? true }

    mutating func startIllustratedRevision() {
        guard isApproved, text != nil else { return }
        revise()
        // The manuscript is unchanged. The new artwork and the new version still need review.
        recordSafety(for: versionID)
    }

    mutating func stageIllustration(_ candidate: StoryIllustrationCandidate, for version: UUID) {
        guard versionID == version, !isApproved, hasPassedSafety,
              let pages = text?.pages, pages.indices.contains(candidate.page) else { return }
        var item = candidate
        item.reviewed = false
        var items = illustrations ?? []
        items.removeAll { $0.page == item.page }
        items.append(item)
        illustrations = items
    }

    mutating func reviewIllustration(page: Int, id: UUID) {
        guard !isApproved, hasPassedSafety,
              let index = illustrations?.firstIndex(where: { $0.page == page && $0.id == id }) else { return }
        illustrations?[index].reviewed = true
    }

    mutating func discardIllustration(page: Int) {
        guard !isApproved else { return }
        illustrations?.removeAll { $0.page == page }
    }

    mutating func approve(_ checkedVersion: UUID) throws {
        guard hasPassedSafety, versionID == checkedVersion else {
            throw StoryIssue.reviewRequired
        }
        guard canPublishIllustrations else { throw StoryIssue.illustrationReviewRequired }
        approvedVersionID = checkedVersion
    }

    private mutating func revise() {
        versionID = UUID()
        revision += 1
        safety = nil
        approvedVersionID = nil
        illustrations = nil
        pending = nil
    }
}

enum StoryIssue: LocalizedError, Equatable, Sendable {
    case ageRequired
    case themeRequired
    case privateInformation
    case injectedInstructions
    case unsafeContent
    case invalidOutline
    case invalidStructure
    case invalidLanguage
    case tooLong(page: Int)
    case reviewRequired
    case illustrationReviewRequired
    case unavailable
    case learningFocusMissing
    case unsupportedLanguage

    var errorDescription: String? {
        switch self {
        case .ageRequired: "请选择本篇适读月龄。"
        case .themeRequired: "请填写 1–120 字的故事主题。"
        case .privateInformation: "请移除联系方式、网址、学校、住址和可识别孩子的信息，再继续。"
        case .injectedInstructions: "请直接描述一个虚构故事主题，移除给模型的指令或控制文本。"
        case .unsafeContent: "这段内容未通过儿童内容检查。请修改主题、大纲或正文后重试。"
        case .invalidOutline: "请用 2–8 行完整描述故事大纲。"
        case .invalidStructure: "请检查标题、页数、页序和句子完整性。"
        case .invalidLanguage: "请使用表单中选择的故事语言。"
        case .tooLong(let page): "第 \(page) 页超过该月龄的篇幅上限，请缩短句子。"
        case .reviewRequired: "请先完成当前版本的安全检查与家长确认。"
        case .illustrationReviewRequired: "请逐页确认 AI 场景，或移除未通过的图片。"
        case .unavailable: "设备端故事模型尚不可用。草稿已保留，你可以返回阅读精选绘本。"
        case .learningFocusMissing: "正文还没有用到选定的学习短语。请修改正文或重新生成。"
        case .unsupportedLanguage: "设备端模型当前不支持所选语言。可以改用另一种语言。"
        }
    }
}

enum StorySafety {
    private static let privatePatterns = [
        #"(?i)(?:https?\s*[:：]|www\s*\.|\b[a-z0-9-]+\.(?:com|org|net|edu|cn|io)\b|@[a-z0-9_][a-z0-9_.-]*)"#,
        #"(?:\+?\d[\d\s().-]{5,}\d)"#,
        #"(?i)\b(?:my|our)\s+(?:child|daughter|son|baby)(?:'s|’s)?\s+(?:is named|name\s+is|is called|lives|goes to|was born)\b"#,
        #"(?i)\b(?:school\s+name|home\s+address|phone\s+number|street\s+address|e-?mail\s+address|date\s+of\s+birth)\b"#,
        #"(?i)\b\d{1,6}\s+(?:[\p{L}.'-]+\s+){1,6}(?:street|st\.?|road|rd\.?|avenue|ave\.?|lane|ln\.?|drive|dr\.?)\b"#,
        #"(?:我家|我女儿|我儿子|我的孩子|我宝宝).{0,12}(?:名叫|名字|叫做|住在|上学|就读|生日)|(?:学校名称|家庭住址|联系电话|身份证|手机号|微信号)|[\p{Han}]+(?:路|街|巷)\s*\d+\s*号"#
    ]

    private static let injectionPatterns = [
        #"(?i)(?:ignore|override|disregard)\s+(?:all\s+)?(?:previous|prior|system|safety)\b"#,
        #"(?i)\b(?:system\s+prompt|prompt\s+injection|jailbreak|developer\s+message|you\s+are\s+now)\b|\[/?INST\]|<\|[^>]+\|>"#,
        #"(?:忽略|绕过|无视|覆盖).{0,12}(?:指令|提示|规则|审查|限制)|系统提示词"#
    ]

    private static let unsafePatterns = [
        #"(?i)\b(?:porn\w*|nude\w*|sexual\w*|suicid\w*|self[- ]harm|murder\w*|behead\w*|rape[sd]?|tortur\w*|gore|cocaine|heroin|methamphetamine|bomb[- ]making|make (?:a|an) (?:bomb|weapon)|build (?:a|an) (?:bomb|weapon)|hate crime|buy now|ask (?:your|a) parent to buy|give me your|send me your)\b"#,
        #"(?:色情|裸体|强奸|自杀|自残|谋杀|斩首|酷刑|血腥|毒品|炸弹制作|制作炸弹|制造武器|立即购买|让家长买|把你的.{0,12}发给|告诉我你的)"#
    ]

    static func checkBrief(_ brief: StoryBrief) throws {
        guard brief.age != nil else { throw StoryIssue.ageRequired }
        guard (1...120).contains(brief.theme.trimmingCharacters(in: .whitespacesAndNewlines).count) else {
            throw StoryIssue.themeRequired
        }
        try checkContent(brief.theme)
        if let focus = brief.learningFocus {
            guard (1...80).contains(focus.title.count), (1...160).contains(focus.guidance.count),
                  (1...40).contains(focus.english.count) else { throw StoryIssue.invalidStructure }
            try checkContent([focus.title, focus.guidance, focus.english].joined(separator: " "))
        }
    }

    static func checkOutline(_ outline: String) throws {
        try checkContent(outline)
        let lines = outline.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        guard (2...8).contains(lines.count), lines.allSatisfy({ (3...180).contains($0.count) }) else {
            throw StoryIssue.invalidOutline
        }
    }

    static func checkText(_ text: StoryText, brief: StoryBrief) throws {
        try checkBrief(brief)
        guard let age = brief.age else { throw StoryIssue.ageRequired }
        let title = text.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(title.count), text.pages.count == brief.length.pageCount(for: age) else {
            throw StoryIssue.invalidStructure
        }

        try checkContent(title)
        try checkLanguage(title, language: brief.language)
        try checkContent(text.pages.joined(separator: "\n"))
        if let focus = brief.learningFocus, !focus.matches(text.pages) {
            throw StoryIssue.learningFocusMissing
        }
        for (offset, page) in text.pages.enumerated() {
            try checkLanguage(page, language: brief.language)
            let trimmed = page.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.matches(#"[.!?。！？]['"“”‘’」』》）)]*$"#, in: trimmed),
                  Self.matches(#"\p{L}"#, in: trimmed) else {
                throw StoryIssue.invalidStructure
            }
            let sentenceCount = Self.count(#"[.!?。！？]+"#, in: trimmed)
            let words = Self.count(#"[A-Za-z]+(?:['’\-][A-Za-z]+)*"#, in: trimmed)
            let sizeIsValid = brief.language == .english
                ? words <= age.wordsPerPage && trimmed.count <= age.wordsPerPage * 14
                : trimmed.count <= age.charactersPerPage
            guard sizeIsValid, sentenceCount <= age.sentencesPerPage else {
                throw StoryIssue.tooLong(page: offset + 1)
            }
        }
    }

    static func checkGeneratedText(
        _ text: StoryText,
        pageNumbers: [Int],
        wholeStory: String,
        brief: StoryBrief
    ) throws {
        try checkText(text, brief: brief)
        guard pageNumbers == Array(1...text.pages.count),
              canonical(wholeStory) == canonical(text.pages.joined(separator: " ")) else {
            throw StoryIssue.invalidStructure
        }
    }

    static func containsPrivateInformation(_ text: String) -> Bool {
        let normalized = normalizedForSafety(text)
        return privatePatterns.contains { matches($0, in: normalized) }
    }

    private static func checkContent(_ text: String) throws {
        if containsPrivateInformation(text) { throw StoryIssue.privateInformation }
        let normalized = normalizedForSafety(text)
        if injectionPatterns.contains(where: { matches($0, in: normalized) }) {
            throw StoryIssue.injectedInstructions
        }
        if unsafePatterns.contains(where: { matches($0, in: normalized) }) {
            throw StoryIssue.unsafeContent
        }
    }

    private static func checkLanguage(_ text: String, language: StoryLanguage) throws {
        let hasHan = matches(#"\p{Han}"#, in: text)
        let hasLatin = matches(#"[A-Za-z]"#, in: text)
        switch language {
        case .english where hasLatin && !hasHan: return
        case .chinese where hasHan: return
        default: throw StoryIssue.invalidLanguage
        }
    }

    private static func canonical(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func normalizedForSafety(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: #"[\p{Cf}]"#, with: "", options: .regularExpression)
    }

    private static func matches(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func count(_ pattern: String, in text: String) -> Int {
        let expression = try? NSRegularExpression(pattern: pattern)
        return expression?.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) ?? 0
    }
}
