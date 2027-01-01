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

        func opening(english: Bool, bedtime: Bool) -> String {
            guard bedtime else { return english ? enOpening : zhOpening }
            switch id {
            case "bunnyPal":
                return english
                    ? "Moon Bunny's long ears nearly tied themselves in a shy knot as it hugged a little moon and tiptoed beside @. "
                    : "月光兔一紧张两只长耳朵差点打成蝴蝶结，它抱紧小月亮轻手轻脚凑到@身边，小声说：“嘘，今晚我安静陪着你。”"
            case "turtle":
                return english
                    ? "Little Turtle straightened its flower shell, counted 'one, two, three,' and settled quietly beside @. "
                    : "小乌龟先轻轻扶正背上的花朵壳，慢悠悠数完“一、二、三”，小声说：“别着急，今晚我静静陪着@。”"
            case "bear":
                return english
                    ? "Brave Bear straightened its red bow and snuggled quietly beside @ with a soft fuzzy hug. "
                    : "勇气小熊先偷偷扶正胸前的红领结，轻轻靠到@身边，给@一个暖暖的小拥抱。"
            case "bird":
                return english
                    ? "Little Chick tucked its wings beside @ and whispered the beat: 'One, two, four—oops, skipped three again! Shh, nice and quiet.' "
                    : "小黄鸟收起翅膀轻轻落在@枕边，压低声音数拍子：“一、二、四——哎呀又跳过三啦，今晚轻轻的。”"
            default:
                return english ? enOpening : zhOpening
            }
        }

        func middle(english: Bool, bedtime: Bool) -> String {
            guard bedtime else { return english ? enMiddle : zhMiddle }
            switch id {
            case "bunnyPal":
                return english
                    ? " Moon Bunny softly looped its long ears into a tiny bow and held its warm moon glow close beside @."
                    : "月光兔轻轻把长耳朵绕了个结，把小月亮的暖光照在@身旁，陪着静静听。"
            case "turtle":
                return english
                    ? " Little Turtle settled its flower shell, counted gently to three, and stayed cozy right beside @."
                    : "小乌龟安安静静扶好花朵壳，心里慢悠悠数了三下，稳稳陪在@身边。"
            case "bear":
                return english
                    ? " Brave Bear smoothed its red bow and patted the quilt softly beside @: 'No rush, I am right here.'"
                    : "勇气小熊悄悄扶正红领结，轻轻拍拍@身旁的被角：“慢慢来，我就在这儿陪着你。”"
            case "bird":
                return english
                    ? " Little Chick perched quietly and whispered, 'One, two, four—oops, skipped three again, right here with you, @.'"
                    : "小黄鸟收拢翅膀蹲在床边，轻轻数着：“一、二、四——又跳过三啦，今晚静静陪着@。”"
            default:
                return english ? enMiddle : zhMiddle
            }
        }

        func closing(english: Bool, bedtime: Bool) -> String {
            guard bedtime else { return english ? enClosing : zhClosing }
            switch id {
            case "bunnyPal":
                return english
                    ? " Moon Bunny untied its floppy ears, brushed @'s hand, and tucked tonight's gentle glow into its moon pocket."
                    : "月光兔解开打结的长耳朵蹭了蹭@的手背，笑眯眯地把今晚的暖意收进月光口袋。"
            case "turtle":
                return english
                    ? " Little Turtle straightened its flower shell, counted softly to three, and wished @ a cozy good night."
                    : "小乌龟扶正花朵壳又轻轻数了三下，守在被角边朝@笑眯眯地说晚安。"
            case "bear":
                return english
                    ? " Brave Bear folded its red bow beside the pillow and whispered a warm good night to @."
                    : "勇气小熊把红领结轻轻折好放在枕边，朝@小声说：“今晚真安心，晚安。”"
            case "bird":
                return english
                    ? " Little Chick hummed a tiny lullaby—'One, two, four...'—then brushed @'s cheek and whispered, 'Three, good night.'"
                    : "小黄鸟收拢翅膀轻轻哼完摇篮曲：“一、二、四……”它蹭蹭@的脸颊，小声补了一句：“三，晚安。”"
            default:
                return english ? enClosing : zhClosing
            }
        }
    }

    static let companions: [Companion] = [
        Companion(
            id: "bunnyPal", zhName: "月光兔", enName: "Moon Bunny",
            zhOpening: "月光兔一紧张两只长耳朵差点打成蝴蝶结，它赶紧抱紧小月亮跳到@身边，小声说：“我们一起出发吧！”",
            zhMiddle: "月光兔害羞得把长耳朵轻轻绕了个结，又把小月亮举高高，偷偷给@照亮前方的路。",
            zhClosing: "月光兔解开打结的长耳朵蹭了蹭@的手背，笑眯眯地把今晚的勇气收进月光口袋。",
            enOpening: "Moon Bunny's long ears nearly tied themselves in a shy knot as it hugged a little moon and hopped beside @. ",
            enMiddle: " Moon Bunny twisted its shy ears into a tiny bow, then lifted its little moon high to light the way for @.",
            enClosing: " Moon Bunny untied its floppy ears, nuzzled @'s hand, and tucked tonight's courage into its moon pocket."
        ),
        Companion(
            id: "turtle", zhName: "小乌龟", enName: "Little Turtle",
            zhOpening: "小乌龟先认真扶正背上的花朵壳，慢悠悠数完“一、二、三”，才点点头说：“别着急，我陪@一步一步来。”",
            zhMiddle: "小乌龟赶紧扶正歪了一点的花朵壳，稳稳数了三下，拍着壳给@打气：“慢一点也没关系！”",
            zhClosing: "小乌龟扶正花朵壳又数了三下，探出小脑袋朝@笑：慢慢走，也能稳稳走到终点。",
            enOpening: "Little Turtle straightened its flower shell, counted 'one, two, three,' and ambled over. 'No rush, @, one step at a time.' ",
            enMiddle: " Little Turtle adjusted its flower shell, counted to three, and tapped it to cheer @ on.",
            enClosing: " Little Turtle straightened its flower shell one last time and smiled at @: slow and steady gets you there."
        ),
        Companion(
            id: "bear", zhName: "勇气小熊", enName: "Brave Bear",
            zhOpening: "勇气小熊其实也有点小紧张，它先偷偷扶正胸前的红领结，再张开毛茸茸的胳膊给@一个大拥抱。",
            zhMiddle: "勇气小熊摸了摸微微发抖的小肚皮，赶紧把红领结扶正，拉住@的衣角说：“深呼吸，我们一起试试看！”",
            zhClosing: "勇气小熊得意地扶正歪掉的红领结，高兴地和@击了个掌：“原来我们比想象中更勇敢！”",
            enOpening: "Brave Bear felt a tiny flutter too, so it straightened its red bow first and gave @ a big fuzzy hug. ",
            enMiddle: " Brave Bear straightened its red bow twice, held onto @'s sleeve, and whispered, 'Let's try together!'",
            enClosing: " Brave Bear straightened its crooked red bow and gave @ a proud high-five!"
        ),
        Companion(
            id: "bird", zhName: "小黄鸟", enName: "Little Chick",
            zhOpening: "小黄鸟扑棱着翅膀抢先落在@肩头，急急忙忙起拍：“一、二、四——哎呀又跳过三啦！不管啦，加油出发！”",
            zhMiddle: "小黄鸟在半空转了个圈，抢拍喊起口号：“一、二、四，@别害怕，跳过三也能稳稳向前！”",
            zhClosing: "小黄鸟拍着翅膀唱完庆功歌：“一、二、四，耶！”它不好意思地蹭蹭@的脸颊，小声补了一句：“三！”",
            enOpening: "Little Chick fluttered onto @'s shoulder and jumped the beat: 'One, two, four—oops, skipped three again! Let's go!' ",
            enMiddle: " Little Chick twirled in the air and chirped ahead of the beat: 'One, two, four—you've got this, @!'",
            enClosing: " Little Chick cheered 'One, two, four, hooray!' then blushed, brushed @'s cheek, and whispered, 'Three!'"
        )
    ]

    private static let playfulScripts: [String: [String]] = {
        guard let file = ReadAlongBook.media("Family/playful.json"),
              let data = try? Data(contentsOf: file),
              let scripts = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return [:] }
        return scripts
    }()

    private static func selectedPlayfulIndices(for count: Int, total: Int) -> [Int] {
        guard total > 0, count > 0 else { return [] }
        if count >= total { return Array(0..<total) }
        if count == 1 { return [0] }
        return (0..<count).map { step in
            step * (total - 1) / (count - 1)
        }
    }

    // Repaginate the approved script, preserving every beat and dialogue turn.
    static func playfulLines(from script: [String], hero: String, portrait: Int, count: Int) -> [String] {
        let target = max(1, count)
        var pages = script.map { CottageSample.render($0, portrait: portrait, name: hero) }
        while pages.count > target {
            let pairs = pages.indices.dropLast()
            let sizes = pages.map(\.count)
            guard let first = pairs.min(by: { sizes[$0] + sizes[$0 + 1] < sizes[$1] + sizes[$1 + 1] }) else { break }
            let next = pages.remove(at: first + 1)
            pages[first] += next
        }
        while pages.count < target {
            var split: (page: Int, cut: String.Index, score: Int)?
            for (page, text) in pages.enumerated() {
                var quoted = false
                for (offset, index) in text.indices.enumerated() {
                    let c = text[index]
                    if c == "“" { quoted = true }
                    if c == "”" { quoted = false }
                    guard !quoted, "。！？”".contains(c) else { continue }
                    let score = min(offset + 1, text.count - offset - 1)
                    guard score > (split?.score ?? 0) else { continue }
                    split = (page, text.index(after: index), score)
                }
            }
            guard let split else { break }
            let text = pages[split.page]
            pages.replaceSubrange(split.page...split.page, with: [
                String(text[..<split.cut]), String(text[split.cut...])
            ])
        }
        return pages
    }

    private static func outlineSummary(for line: String) -> String {
        let terminators: Set<Character> = ["。", "！", "？"]
        let quoteTerminators: Set<Character> = ["。", "！", "？", "…"]
        var inQuote = false
        var count = 0
        var previous: Character?
        for index in line.indices {
            let ch = line[index]
            count += 1
            let hasRemaining = line.index(after: index) < line.endIndex
            if ch == "“" {
                inQuote = true
            } else if ch == "”" {
                inQuote = false
                if let previous, quoteTerminators.contains(previous), count >= 6, hasRemaining {
                    return String(line[...index])
                }
            } else if terminators.contains(ch), !inQuote, count >= 6, hasRemaining {
                return String(line[...index])
            }
            previous = ch
        }
        let totalCount = line.count
        inQuote = false
        count = 0
        for index in line.indices {
            let ch = line[index]
            count += 1
            if ch == "“" {
                inQuote = true
            } else if ch == "”" {
                inQuote = false
            } else if (ch == "：" || ch == "，"), !inQuote, count >= 6, totalCount - count >= 4 {
                return String(line[..<index])
            }
        }
        return String(line.prefix(max(1, line.count / 2))) + "…"
    }

    static func companion(for id: String?, variant: Int = 0) -> Companion {
        let start = id.flatMap { target in companions.firstIndex { $0.id == target } } ?? 0
        let offset = max(0, variant)
        return companions[(start + offset) % companions.count]
    }

    static func isBedtimeScenario(_ scenarioID: String) -> Bool {
        ["sleep", "pacifier", "trip", "baby"].contains(scenarioID)
    }

    static func interestDetail(for interest: String, hero: String, english: Bool, bedtime: Bool = false) -> String {
        if bedtime {
            switch interest {
            case "恐龙":
                return english
                    ? " \(hero) tucked a favorite dinosaur toy beside the pillow so it could keep quiet company."
                    : "\(hero)轻轻抱住最喜欢的恐龙小玩具，把它安顿在枕头边，让小恐龙安静陪在身旁。"
            case "太空":
                return english
                    ? " \(hero) rested a tiny space rocket toy on the blanket, gathering soft starlight for the night."
                    : "\(hero)轻轻摸了摸枕边的小火箭玩具，像把满天星光悄悄收进了温暖的被窝里。"
            case "火车":
                return english
                    ? " \(hero) parked a favorite toy train at its bedside station so it could rest quietly too."
                    : "\(hero)把心爱的小火车玩具停在床头小站里，轻轻说声晚安，让小火车也歇一歇。"
            case "动物":
                return english
                    ? " \(hero) cuddled a soft hedgehog plush as if all the woodland friends were getting cozy for sleep."
                    : "\(hero)抱了抱床边的小刺猬玩偶，好像小动物们也正乖乖盖好被子准备睡觉。"
            case "海洋":
                return english
                    ? " \(hero) held a smooth ocean seashell to one ear, listening to a soft hush of waves in the dark."
                    : "\(hero)把圆溜溜的小海螺轻轻贴在耳边，听着像温柔海浪一样的沙沙声，心里慢慢静了下来。"
            case "魔法":
                return english
                    ? " \(hero) set a little magic wand beside the pillow and whispered a gentle bedtime wish."
                    : "\(hero)把小魔法棒轻轻放在枕头边，小声念了一句温柔的晚安小咒语。"
            case "森林":
                return english
                    ? " \(hero) traced the tiny lines on a forest leaf bookmark, imagining a soft evening breeze through the trees."
                    : "\(hero)轻轻摸了摸画满小细纹的小树叶书签，好像听见森林里的晚风在温柔吹过。"
            case "彩虹":
                return english
                    ? " \(hero) leaned a rainbow pinwheel by the bed and softly counted its seven quiet colors."
                    : "\(hero)把小彩虹风车轻轻靠在床头，数着七种柔和的颜色，慢慢放松了下来。"
            default:
                return english
                    ? " \(hero) patted a favorite little treasure beside the pillow, inviting it to rest close by tonight."
                    : "\(hero)轻轻拍了拍床边的\(interest)小宝贝，请它今晚一起乖乖陪在被窝旁。"
            }
        }
        switch interest {
        case "恐龙":
            return english
                ? " \(hero) held up a favorite dinosaur toy as a tiny scout, peeking ahead to check if the coast was clear."
                : "\(hero)把最喜欢的恐龙小玩具举到眼前当探路员，小恐龙张着圆圆的小嘴，好像在替前面探听动静。"
        case "太空":
            return english
                ? " \(hero) gripped a tiny space rocket toy and whispered 'three, two, one' to fire up the boosters for the adventure."
                : "\(hero)握紧手里的小火箭玩具，小声倒数“三、二、一”，假装给接下来的小冒险点亮推进器。"
        case "火车":
            return english
                ? " \(hero) rolled a favorite toy train forward with a soft choo-choo whistle, pulling the jitters far behind."
                : "\(hero)推着心爱的小火车玩具往前咕噜噜一滑，呜呜吹响发车汽笛，把紧张悄悄拉在车尾后面。"
        case "动物":
            return english
                ? " \(hero) opened a favorite animal picture book and picked the bravest little hedgehog as a trail guide."
                : "\(hero)翻开随身带的小动物绘本，挑出最勇敢的小刺猬当向导，准备一起闯过这一关。"
        case "海洋":
            return english
                ? " \(hero) held a smooth ocean seashell to one ear, letting the gentle hush of waves calm the butterflies inside."
                : "\(hero)把圆溜溜的小海螺贴在耳边听了一会儿，好像有温柔的海浪在悄悄给心里降温。"
        case "魔法":
            return english
                ? " \(hero) traced a sparkling arc with a little magic wand and whispered a secret spell for extra courage."
                : "\(hero)对着空气画了一道亮晶晶的弧线，挥挥小魔法棒念出暗号：“嘀哩咕噜，勇敢变出来！”"
        case "森林":
            return english
                ? " \(hero) held up a crisp forest leaf like a tiny woodland compass, pointing bravely toward the path ahead."
                : "\(hero)捏着一片画满小细纹的小树叶当指南针，迎着微风指了指前方，像正走进秘密森林。"
        case "彩虹":
            return english
                ? " \(hero) blew a gentle breath on a bright rainbow pinwheel, spinning seven colorful sparks along the path."
                : "\(hero)轻轻吹了一口气，手里的小彩虹风车呼啦啦转起来，把七彩光点洒在脚边当路标。"
        default:
            return english
                ? " \(hero) patted a favorite little treasure, inviting it to be today's brave helper."
                : "\(hero)拍了拍随身带着的\(interest)小宝贝，请它当今天的小助手，一起迎接接下来的考验。"
        }
    }

    static func parentHighlights(for scenarioID: String, english: Bool) -> (hook: String, refrain: String) {
        switch scenarioID {
        case "brush":
            return english
                ? ("Turns a tight-lipped brushing standoff into a bubble-train game where your child plays traffic-light boss for the ticklish back tooth.",
                   "Toot-toot, swish-swish!")
                : ("用“小嘴巴今日关门”接住刷牙怕痒，让孩子当红绿灯小指挥开泡泡火车，轻松刷亮最里面那颗大牙。",
                   "嘟嘟嘟，刷刷刷")
        case "school":
            return english
                ? ("Meets drop-off jitters with arguing feet and three secret pocket hugs, until a red block bridge brings a new friend.",
                   "Hello there!")
                : ("从两只脚在门口吵架接住入园舍不得，往胸前小口袋吹进三个暖抱抱，靠红积木搭桥交到新朋友。",
                   "你好呀")
        case "sleep":
            return english
                ? ("Turns spooky crooked wall shadows into friendly bunny slippers, leaving a cozy door crack for Mom's footsteps at bedtime.",
                   "Rustle, rustle")
                : ("把手电筒找出的兔拖鞋长耳朵影子变成睡前朋友，留一道听得见妈妈脚步声的小门缝，听着沙沙声安心睡着。",
                   "沙，沙沙")
        case "shot":
            return english
                ? ("Skips 'don't cry' talks with a ten-pound bear checkup and honest comfort, blowing at a plump cloud until Bear and Dad share a star.",
                   "Thump, thump, thump!")
                : ("不催孩子别哭，先让突然重了十斤的小熊看诊听心跳，坦诚打针会有点疼，陪孩子吹胖云、一起捧回星星奖。",
                   "咚咚咚咚咚")
        case "trip":
            return english
                ? ("Opens with a hidden slipper and turns two nights apart into a crescent-moon pocket, an ear-touch code, and a paper moon on the desk.",
                   "Mwah!")
                : ("从藏起一只拖鞋的真实小舍不得开场，把晚安存进月亮口袋和摸耳朵暗号，乌云挡住就在桌上画出自己的纸月亮。",
                   "啵！")
        case "share":
            return english
                ? ("Skips forced sharing by letting two rocket captains trade steering after three star taps and chase a golden meteor shower together.",
                   "Three, two, one, blast off!")
                : ("不硬劝快分享，让两位船长用“飞过三颗星拍三下就换人”达成约定，一人掌舵一人举望远镜追上流星雨。",
                   "三、二、一，发射！")
        case "pacifier":
            return english
                ? ("Skips taking Binky away by tucking it into a cozy yellow box and humming gently through bedtime's little wave of missing it.",
                   "Good night, see you in the morning.")
                : ("不硬抢安抚奶嘴，和小羊的满摇篮说算啦，把奶嘴轻轻哄进小黄盒里睡下，用歌声温柔接住睡前的一点点想念。",
                   "晚安，明早见。")
        case "baby":
            return english
                ? ("Honors an older sibling's frustration when Baby cries, laying the ten-minute hourglass flat and saving 'Three!' for Mom.",
                   "Three!")
                : ("直面二宝哭闹打断数数的委屈，把小沙漏轻轻放倒让十分钟肯等一等，把那声最重要的“三”留给妈妈。",
                   "三！")
        default:
            return english
                ? ("Turns tonight's big feelings into a gentle adventure your child can navigate with you.",
                   "Deep breath—let's try together!")
                : ("把今晚的小情绪变成一场温柔冒险，陪孩子在故事里找到自己的办法。",
                   "深呼吸，我们一起试试看！")
        }
    }

    let source: ReadAlongBook
    let pages: [Page]
    let companion: Companion
    let parentHook: String
    let refrain: String
    var ideaIndex = 0
    var partnerIndex = 0

    init(scenario: FamilyScenario, english: Bool, portrait: Int, count: Int = 10, variant: Int = 0,
         companionID: String? = nil, interests: [String] = [], series: UUID? = nil, episode: Int? = nil) {
        let setting = ["trip", "sleep"].contains(scenario.id) ? "night" : (scenario.id == "school" ? "forest" : "room")
        let art = "Cottage/" + setting + ".jpg"
        let hero = CottageWardrobe(portrait: portrait).heroName(english: english)
        let selectedCompanion = Self.companion(for: companionID, variant: variant)
        self.companion = selectedCompanion
        let approved = english ? nil : CottageSample.collection.first { $0.title == scenario.zh }
        let highlights = approved.map { (hook: $0.hook, refrain: $0.refrain) }
            ?? Self.parentHighlights(for: scenario.id, english: english)
        self.parentHook = highlights.hook
        self.refrain = highlights.refrain

        let isAlternativeIdea = FamilyScenario.alternativeIdeas.contains(where: { $0.zh == scenario.zh })
        let bedtime = Self.isBedtimeScenario(scenario.id)
        let opening = selectedCompanion.opening(english: english, bedtime: bedtime).replacingOccurrences(of: "@", with: hero)
        let middle = selectedCompanion.middle(english: english, bedtime: bedtime).replacingOccurrences(of: "@", with: hero)
        let closing = selectedCompanion.closing(english: english, bedtime: bedtime).replacingOccurrences(of: "@", with: hero)

        source = ReadAlongBook(id: UUID(), versionID: UUID(), title: english ? scenario.en : scenario.zh,
            language: english ? "en-US" : "zh-CN", ageBand: "3–6", category: scenario.title, source: "preview",
            reader: nil, storyCode: nil, seriesId: series, episodeNo: episode, voiceId: "preview",
            pages: [], cover: nil, onShelf: false, quickVersionID: nil)

        if !english, !isAlternativeIdea, let rawScript = Self.playfulScripts[scenario.id], !rawScript.isEmpty {
            let picked = Self.playfulLines(from: rawScript, hero: hero, portrait: portrait, count: count)
            let outlines = picked.map(Self.outlineSummary(for:))
            var texts = picked
            if let motif = interests.first, texts.indices.contains(1) {
                texts[1] += Self.interestDetail(for: motif, hero: hero, english: false, bedtime: bedtime)
            }
            if texts.indices.contains(0) {
                let seriesPrefix = series != nil ? (bedtime ? "今晚，又有了新故事。" : "第二天，又有了新故事。") : ""
                texts[0] = seriesPrefix + opening + texts[0]
            }
            let middleIndex = texts.count / 2
            if texts.indices.contains(middleIndex) {
                texts[middleIndex] += middle
            }
            if let lastIndex = texts.indices.last {
                texts[lastIndex] += closing
            }
            pages = zip(outlines, texts).map { Page(outline: $0, text: $1, art: art) }
            return
        }

        let baseOutlines = (english ? scenario.english : scenario.chinese).map {
            $0.replacingOccurrences(of: "@", with: hero)
        }
        let details = (english ? scenario.extraEnglish : scenario.extraChinese).map {
            $0.replacingOccurrences(of: "@", with: hero)
        }
        let targetCount = max(1, count)
        var pairs: [(outline: String, text: String)]
        if targetCount <= baseOutlines.count {
            let picked = Self.selectedPlayfulIndices(for: targetCount, total: baseOutlines.count)
            pairs = picked.map { i in
                let outline = baseOutlines[i]
                let text = isAlternativeIdea && details.indices.contains(i)
                    ? outline + (english ? " " : "") + details[i]
                    : outline
                return (outline, text)
            }
        } else {
            let extraBudget = min(details.count, targetCount - baseOutlines.count)
            let expandIndices: Set<Int>
            if extraBudget >= baseOutlines.count {
                expandIndices = Set(baseOutlines.indices)
            } else if targetCount == 12 && baseOutlines.count == 8 {
                expandIndices = Set([0, 2, 4, 6])
            } else if targetCount == 10 && baseOutlines.count == 8 {
                expandIndices = Set([2, 5])
            } else {
                expandIndices = Set(Self.selectedPlayfulIndices(for: extraBudget, total: baseOutlines.count))
            }
            pairs = baseOutlines.indices.flatMap { i -> [(String, String)] in
                let outline = baseOutlines[i]
                if expandIndices.contains(i), details.indices.contains(i) {
                    return [(outline, outline), (details[i], details[i])]
                }
                let text = isAlternativeIdea && details.indices.contains(i)
                    ? outline + (english ? " " : "") + details[i]
                    : outline
                return [(outline, text)]
            }
        }
        if let motif = interests.first, pairs.indices.contains(1) {
            pairs[1].text += Self.interestDetail(for: motif, hero: hero, english: english, bedtime: bedtime)
        }
        if pairs.indices.contains(0) {
            let prefix = series != nil
                ? (english
                    ? (bedtime ? "The next night, a new cozy story began. " : "The next morning, a new adventure began. ")
                    : (bedtime ? "今晚，又有了新故事。" : "第二天，又有了新故事。"))
                : ""
            pairs[0].text = prefix + opening + pairs[0].text
        }
        let middleIndex = pairs.count / 2
        if pairs.indices.contains(middleIndex) {
            pairs[middleIndex].text += middle
        }
        if let lastIndex = pairs.indices.last {
            pairs[lastIndex].text += closing
        }
        pages = pairs.map { Page(outline: $0.outline, text: $0.text, art: art) }
    }

    init?(source: ReadAlongBook, count: Int) {
        let lines = source.pages.flatMap { page in page.sentences.map { ($0, page.art) } }
        guard [6, 8, 10, 12].contains(count), count <= lines.count else { return nil }
        self.source = source
        self.companion = Self.companions[0]
        let highlights = Self.parentHighlights(for: source.storyCode ?? "", english: source.language != "zh-CN")
        self.parentHook = highlights.hook
        self.refrain = highlights.refrain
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
    @State private var length = FamilyLength.suggested(months: nil)
    @State private var interests = [String]()
    @State private var variant = 0
    @State private var idea = 0
    @State private var history = [PreviewStory]()
    @State private var lengthInitialized = false
    @State private var look = CottageWardrobe()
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
            StoryHookHighlightCard(parentHook: draft.parentHook, refrain: draft.refrain)
            Text(reviewing ? "本机示例未调用 AI 审核。翻看后确认整本即可加入书架。" : "共 \(length) 页 · 本地情节演示，下一步选择声音。")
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
                DisclosureGroup("翻看整本图文 · \(draft.pages.count) 页") {
                    ForEach(draft.pages.indices, id: \.self) { index in
                        pageCard(draft.pages[index], index: index)
                    }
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
            let prefs = ReadAlongLocalPreferences(profile: profile)
            prefs.remember(dressed, version: scope.version)
            prefs.remember(StoryReadingGuide(refrain: draft.refrain, interactionCues: nil), version: scope.version)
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
