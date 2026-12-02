import Foundation

enum AdventureChapter: Int, CaseIterable, Identifiable {
    case breakfast, park, rain

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .breakfast: "早餐小厨房"
        case .park: "公园里的朋友"
        case .rain: "雨天小侦探"
        }
    }

    var icon: String {
        switch self {
        case .breakfast: "cup.and.saucer.fill"
        case .park: "tree.fill"
        case .rain: "cloud.rain.fill"
        }
    }

    var reward: String {
        switch self {
        case .breakfast: "小厨师围裙"
        case .park: "公园好朋友徽章"
        case .rain: "雨天探险家徽章"
        }
    }

    var levels: [BreakfastLevel] { BreakfastLevel.allCases.filter { $0.chapter == self } }
}

enum AdventureTier: String, Equatable {
    case guided, practice, challenge

    var label: String {
        switch self {
        case .guided: "一起练"
        case .practice: "自己试一试"
        case .challenge: "用到新情境"
        }
    }
}

enum AdventureTerm: String, Codable, CaseIterable, Identifiable {
    case cup, water, give, ball, please, share, boots, umbrella, dry

    var id: String { rawValue }

    var english: String {
        switch self {
        case .give: "Here you are."
        default: rawValue
        }
    }

    var chinese: String {
        switch self {
        case .cup: "杯子"
        case .water: "水"
        case .give: "给你"
        case .ball: "球"
        case .please: "请"
        case .share: "分享"
        case .boots: "靴子"
        case .umbrella: "雨伞"
        case .dry: "干的"
        }
    }

    var icon: String {
        switch self {
        case .cup: "cup.and.saucer.fill"
        case .water: "drop.fill"
        case .give: "hand.raised.fill"
        case .ball: "soccerball"
        case .please: "bubble.left.fill"
        case .share: "heart.fill"
        case .boots: "shoe.fill"
        case .umbrella: "umbrella.fill"
        case .dry: "sun.max.fill"
        }
    }

    var recapLine: String {
        switch self {
        case .cup: "I put my cup by the door."
        case .water: "I have some water."
        case .give: "I pass a cup to my friend. Here you are!"
        case .ball: "My ball is by the door."
        case .please: "“A towel, please,” I say."
        case .share: "We share the crayons."
        case .boots: "My boots are by the door."
        case .umbrella: "Here is my umbrella."
        case .dry: "My shoes are dry now."
        }
    }
}

struct AdventureQuestion: Equatable, Identifiable {
    let id: String
    let target: AdventureTerm
    let prompt: String
    let items: [String]
    let correct: Int
    let hint: String
    let modelLine: String
    var isReview = false

    static func review(_ term: AdventureTerm, at level: BreakfastLevel) -> AdventureQuestion {
        let alternatives: [AdventureTerm]
        switch term {
        case .cup: alternatives = [.water, .ball]
        case .water: alternatives = [.boots, .cup]
        case .give: alternatives = [.please, .share]
        case .ball: alternatives = [.boots, .cup]
        case .please: alternatives = [.give, .share]
        case .share: alternatives = [.please, .give]
        case .boots: alternatives = [.umbrella, .ball]
        case .umbrella: alternatives = [.boots, .cup]
        case .dry: alternatives = [.water, .boots]
        }
        var choices = alternatives.map(\.chinese)
        let position = level.rawValue % 3
        choices.insert(term.chinese, at: position)
        return AdventureQuestion(id: "review:\(level.id):\(term.rawValue)", target: term,
                                 prompt: "复习一下，\(term.english) 是什么意思？", items: choices, correct: position,
                                 hint: "\(term.english) 的意思是「\(term.chinese)」。",
                                 modelLine: term.english, isReview: true)
    }
}

struct AdventureLessonPlan {
    let tier: AdventureTier
    let quiz: AdventureQuestion
    let review: AdventureQuestion?
    let storyPages: [String]
    let storyIcons: [String]
}

struct AdventureLesson {
    struct Choices {
        let prompt: String
        let items: [String]
        let correct: Int
        let hint: String

        init(_ prompt: String, _ items: [String], _ correct: Int, _ hint: String) {
            self.prompt = prompt
            self.items = items
            self.correct = correct
            self.hint = hint
        }
    }

    let level: BreakfastLevel
    let title: String
    let icon: String
    let togetherPrompt: String
    let modelLine: String
    let target: AdventureTerm
    let guided: Choices
    let practice: Choices
    let challenge: Choices
    var storyPages: [String] = []
    var storyIcons: [String] = []

    func question(for tier: AdventureTier) -> AdventureQuestion {
        let choices: Choices
        switch tier {
        case .guided: choices = guided
        case .practice: choices = practice
        case .challenge: choices = challenge
        }
        return AdventureQuestion(id: "lesson:\(level.id):\(tier.rawValue)", target: target,
                                 prompt: choices.prompt, items: choices.items,
                                 correct: choices.correct, hint: choices.hint, modelLine: modelLine)
    }
}

extension BreakfastLevel {
    var lesson: AdventureLesson {
        switch self {
        case .cup:
            .init(level: self, title: "找到杯子", icon: "cup.and.saucer.fill",
                  togetherPrompt: "家长拿起一个空杯子，说 Cup. 请孩子看一看或指一指。",
                  modelLine: "Cup.", target: .cup,
                  guided: .init("听一听，哪个是 cup？", ["🍎 苹果", "☕ 杯子", "🥣 碗"], 1, "Cup 是杯子。"),
                  practice: .init("把水倒进杯子。哪个词是「杯子」？", ["bowl", "cup", "water"], 1, "Cup 是能拿在手上的杯子。"),
                  challenge: .init("桌上只有一个碗。哪个句子是在要杯子？",
                                   ["Here is a bowl.", "May I have a cup?", "I see some water."], 1, "Have a cup 是拿到一个杯子。"))
        case .request:
            .init(level: self, title: "请给我一点水", icon: "drop.fill",
                  togetherPrompt: "家长用手势表示想喝水，再说 Water, please. 给孩子一点时间，用动作或声音回应。",
                  modelLine: "Water, please.", target: .water,
                  guided: .init("想喝水，可以说哪一句？", ["Water, please.", "Good night.", "It is red."], 0, "Water 是水。"),
                  practice: .init("把缺少的词补上：___, please.（请给我点水。）",
                                  ["Cup", "Water", "Apple"], 1, "Water 是要喝的水。"),
                  challenge: .init("运动后想喝水。哪个请求最合适？",
                                   ["May I have some water?", "May I open the door?", "May I see the picture?"], 0, "Some water 表示一点水。"))
        case .story:
            .init(level: self, title: "读早餐绘本", icon: "book.fill",
                  togetherPrompt: "家长读完三页，再和孩子一起指一指故事里的杯子。",
                  modelLine: "Here is a cup.", target: .cup,
                  guided: .init("故事里，主人公看到的是什么？", ["🧸 玩具", "📚 书", "☕ 杯子"], 2, "开头说的是 Here is a cup."),
                  practice: .init("第一句话里，哪一个英语词指杯子？", ["water", "cup", "breakfast"], 1, "回到第一句找 cup。"),
                  challenge: .init("读完故事，哪个句子能准确描述第一幕？",
                                   ["The story begins with a cup.", "The friends find a ball.", "The story begins in the rain."], 0, "第一幕里出现的是 a cup。"),
                  storyPages: ["Here is a cup.", "Water, please. Here you are!", "We share our breakfast."],
                  storyIcons: ["cup.and.saucer.fill", "drop.fill", "heart.fill"])
        case .share:
            .init(level: self, title: "帮朋友准备早餐", icon: "heart.fill",
                  togetherPrompt: "用玩具当朋友。家长递出空杯说 Here you are. 和孩子轮流做这个动作。",
                  modelLine: "Here you are.", target: .give,
                  guided: .init("你递水给朋友时，可以说哪一句？", ["Good night.", "Here you are.", "I see a cat."], 1, "Here you are. 是把东西递给别人时说的「给你」。"),
                  practice: .init("朋友说 A cup, please. 你递给他时怎么回应？",
                                  ["Water, please.", "See you tomorrow.", "Here you are."], 2, "把杯子递过去时，可以说 Here you are."),
                  challenge: .init("换一个场景：同桌想借橡皮。你递过去时，哪句最合适？",
                                   ["Here you are.", "I am thirsty.", "Where is my cup?"], 0, "Here you are. 可以在递东西时使用。"))
        case .parkBall:
            .init(level: self, title: "在公园找到球", icon: "soccerball",
                  togetherPrompt: "家长指着球说 Ball. 把球轻轻滚给孩子，让孩子看一看。",
                  modelLine: "Ball.", target: .ball,
                  guided: .init("哪个是 ball？", ["⚽ 球", "🌳 树", "☕ 杯子"], 0, "Ball 是可以滚动的球。"),
                  practice: .init("公园里有一只球。把缺少的词补上：I see a ___.", ["tree", "ball", "cup"], 1, "看到球时说 I see a ball."),
                  challenge: .init("朋友把玩具滚给你。哪一句能说明你接到的是球？",
                                   ["I have a leaf.", "I have a ball.", "I have some water."], 1, "Ball 指球，a ball 指一个球。"))
        case .parkRequest:
            .init(level: self, title: "礼貌地借球", icon: "bubble.left.fill",
                  togetherPrompt: "家长拿着球示范 Ball, please. 给孩子机会用动作或声音示意想要。",
                  modelLine: "Ball, please.", target: .please,
                  guided: .init("想礼貌地借球，可以说哪一句？", ["Good night.", "Ball, please.", "It is red."], 1, "在想要的东西后面加 please。"),
                  practice: .init("Ball, please. 里哪个词让请求更有礼貌？", ["ball", "water", "please"], 2, "Please 是「请」。"),
                  challenge: .init("现在你想借一支笔。哪句话把今天的礼貌用语用对了？",
                                   ["A pen, please.", "Here is my ball.", "I see the park."], 0, "请对方给你东西时，可以在末尾加 please。"))
        case .parkStory:
            .init(level: self, title: "读公园绘本", icon: "book.fill",
                  togetherPrompt: "一起读公园绘本，让孩子找一找谁拿到了球。",
                  modelLine: "I see a ball.", target: .ball,
                  guided: .init("故事里朋友拿来玩的是？", ["📚 书", "⚽ 球", "☂️ 雨伞"], 1, "第一页里有 I see a ball."),
                  practice: .init("朋友最后分享了什么？", ["a cup", "an umbrella", "a ball"], 2, "最后一页写着 We share the ball."),
                  challenge: .init("哪个句子同时符合公园故事里休息和玩耍的情节？",
                                   ["We drink water and share the ball.", "We find boots and go home.", "We put an umbrella away."], 0, "故事里有 drink water 和 share the ball 两处线索。"),
                  storyPages: ["I see a ball in the park.", "We drink water from a cup. Ball, please!", "Here you are. We share the ball."],
                  storyIcons: ["soccerball", "drop.fill", "heart.fill"])
        case .parkShare:
            .init(level: self, title: "和朋友轮流玩", icon: "heart.fill",
                  togetherPrompt: "家长说 We share the ball. 和孩子轮流拿球，再互相递回去。",
                  modelLine: "We share the ball.", target: .share,
                  guided: .init("We share the ball. 是什么意思？", ["我们分享这个球。", "我们找杯子。", "我们要回家。"], 0, "Share 是分享。"),
                  practice: .init("朋友都想玩同一个球。哪句话是在提议分享？",
                                  ["I need water.", "Let's share the ball.", "I see an umbrella."], 1, "Let's share 表示建议一起分享。"),
                  challenge: .init("把公园里学的分享用到教室。朋友也想用蜡笔，你可以说？",
                                   ["Here is my umbrella.", "Water, please.", "Let's share the crayons."], 2, "Share 可以用在分享其他东西时。"))
        case .rainBoots:
            .init(level: self, title: "找到雨靴", icon: "shoe.fill",
                  togetherPrompt: "家长指着鞋子或靴子，说 Boots. 请孩子看一看或指一指。",
                  modelLine: "Boots.", target: .boots,
                  guided: .init("下雨时，哪个是 boots？", ["⚽ 球", "👢 靴子", "☕ 杯子"], 1, "Boots 是靴子。"),
                  practice: .init("想说「我的靴子在门边」，哪个词表示靴子？", ["cup", "ball", "boots"], 2, "Boots 是复数形式，常用来指一双靴子。"),
                  challenge: .init("门边放着一双雨靴。哪个句子描述得合适？",
                                   ["My boots are by the door.", "My cup is on the table.", "A ball is in the park."], 0, "My boots 表示「我的靴子」。"))
        case .rainRequest:
            .init(level: self, title: "出门前找雨伞", icon: "umbrella.fill",
                  togetherPrompt: "家长指着未打开的雨伞，说 Umbrella. 模仿下雨动作。",
                  modelLine: "An umbrella, please.", target: .umbrella,
                  guided: .init("听一听，哪个是 umbrella？", ["☂️ 雨伞", "👢 雨靴", "⚽ 球"], 0, "Umbrella 是雨伞。"),
                  practice: .init("要礼貌地借雨伞，你可以说？",
                                  ["A ball, please.", "An umbrella, please.", "A cup, please."], 1, "An umbrella 表示一把雨伞。"),
                  challenge: .init("朋友看见下雨问你需要什么，你想借伞。选一句合适的回答。",
                                   ["I see a ball.", "May I have some water?", "May I borrow an umbrella?"], 2, "Borrow an umbrella 表示借一把伞。"))
        case .rainStory:
            .init(level: self, title: "读雨天绘本", icon: "book.fill",
                  togetherPrompt: "家长慢慢读雨天绘本，让孩子指一指雨伞。",
                  modelLine: "Here is my umbrella.", target: .umbrella,
                  guided: .init("故事里，用来挡雨的是什么？", ["☂️ 雨伞", "⚽ 球", "☕ 杯子"], 0, "故事里说 Here is my umbrella."),
                  practice: .init("哪两个东西出现在下雨时的故事里？",
                                  ["a pencil and a bowl", "a hat and a book", "boots and an umbrella"], 2, "第一页有 boots，第二页有 umbrella。"),
                  challenge: .init("结合前两页，为什么主人公请求拿一把雨伞？",
                                   ["It is time for breakfast.", "It is raining.", "The friends lost the ball."], 1, "第一页说 It is raining，第二页才请求拿伞。"),
                  storyPages: ["My boots are by the door. It is raining.", "An umbrella, please. Here you are!", "We are dry indoors. We share the ball."],
                  storyIcons: ["shoe.fill", "umbrella.fill", "soccerball"])
        case .rainShare:
            .init(level: self, title: "收好雨具", icon: "sun.max.fill",
                  togetherPrompt: "家长拿来一条干毛巾，说 Dry. 给孩子摸一摸干毛巾，也可以观察另一条微湿的毛巾。",
                  modelLine: "My shoes are dry.", target: .dry,
                  guided: .init("Dry 的意思是？", ["干的", "红色的", "圆的"], 0, "干毛巾可以说 a dry towel。"),
                  practice: .init("鞋子已经干了。你可以说？", ["My boots are red.", "My shoes are dry.", "I have a ball."], 1, "Dry 用来表示没有水或湿气。"),
                  challenge: .init("换一个场景：拿了一条没有水的毛巾。哪个说法合适？",
                                   ["This towel is red.", "This towel is wet.", "This towel is dry."], 2, "没有水的毛巾是 dry。"))
        }
    }
}
