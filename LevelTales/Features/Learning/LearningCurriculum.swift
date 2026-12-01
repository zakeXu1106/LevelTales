import Foundation

enum LearningAgeBand: Int, CaseIterable, Identifiable {
    case infant, toddler, preschool, schoolAge

    var id: Self { self }

    init(months: Int) {
        switch months {
        case ..<24: self = .infant
        case 24..<48: self = .toddler
        case 48..<72: self = .preschool
        default: self = .schoolAge
        }
    }

    var title: String {
        switch self {
        case .infant: "0–23 月龄"
        case .toddler: "24–47 月龄"
        case .preschool: "48–71 月龄"
        case .schoolAge: "72 月龄及以上"
        }
    }

    var guidance: String {
        switch self {
        case .infant: "由大人示范，孩子可以听声音、看动作或用自己的方式回应。"
        case .toddler: "把短句和动作配在一起，给孩子时间用手势或词语回应。"
        case .preschool: "用熟悉的物品做来回练习，鼓励孩子自己说一句。"
        case .schoolAge: "用英语做选择、说理由，再和大人交换角色。"
        }
    }
}

enum LearningUnitKind: CaseIterable {
    case course, scene, activity

    var title: String {
        switch self {
        case .course: "分龄启蒙"
        case .scene: "生活场景英语"
        case .activity: "亲子活动"
        }
    }

    var singularTitle: String {
        switch self {
        case .course: "启蒙课程"
        case .scene: "场景练习"
        case .activity: "亲子活动"
        }
    }

    var symbol: String {
        switch self {
        case .course: "book"
        case .scene: "bubble.left.and.bubble.right"
        case .activity: "hands.sparkles"
        }
    }
}

struct LearningPhrase: Hashable {
    let english: String
    let chinese: String

    init(_ english: String, _ chinese: String) {
        self.english = english
        self.chinese = chinese
    }
}

struct LearningUnit: Identifiable {
    let id: String
    let ageBand: LearningAgeBand
    let kind: LearningUnitKind
    let title: String
    let goal: String
    let minutes: Int
    let phrases: [LearningPhrase]
    let steps: [String]
}

enum LearningCurriculum {
    static func suggestions(for ageBand: LearningAgeBand, on date: Date = .now,
                            calendar: Calendar = .current) -> [LearningUnit] {
        let day = abs(calendar.ordinality(of: .day, in: .era, for: date) ?? 0)
        return [LearningUnitKind.course, .activity].compactMap { kind in
            let options = units.filter { $0.ageBand == ageBand && $0.kind == kind }
            return options.isEmpty ? nil : options[day % options.count]
        }
    }

    static let units: [LearningUnit] = [
        .init(id: "infant-hello", ageBand: .infant, kind: .course, title: "听见问候",
              goal: "把简单问候与挥手联系起来。", minutes: 2,
              phrases: [.init("Hello!", "你好！"), .init("Bye-bye!", "再见！")],
              steps: ["孩子醒着、愿意互动时，在能看见你脸的位置说 Hello!，同时挥手。",
                      "停一停看看孩子的表情或动作。结束时挥手说 Bye-bye!。"]),
        .init(id: "infant-face", ageBand: .infant, kind: .course, title: "听一听，指一指",
              goal: "听两个常见的身体部位词。", minutes: 2,
              phrases: [.init("Nose.", "鼻子。"), .init("Hand.", "手。")],
              steps: ["先指自己的鼻子，说 Nose.，停一会儿再张开自己的手，说 Hand.。",
                      "观察孩子更愿意看哪个动作，把那个词慢慢再说一遍。"]),
        .init(id: "infant-dress", ageBand: .infant, kind: .scene, title: "换衣服",
              goal: "在穿衣的自然动作里听到英文短句。", minutes: 2,
              phrases: [.init("A sock.", "一只袜子。"), .init("Sock on!", "袜子穿好啦！")],
              steps: ["换衣时拿起孩子自己的袜子，给孩子看一眼并说 A sock.。",
                      "照常把袜子穿好，再说 Sock on!。下次换衣时重复。"]),
        .init(id: "infant-bed", ageBand: .infant, kind: .scene, title: "晚安时刻",
              goal: "听见熟悉、简短的睡前告别。", minutes: 2,
              phrases: [.init("Good night.", "晚安。"), .init("See you in the morning.", "明早见。")],
              steps: ["照常准备睡觉，等孩子安静下来后用轻柔的声音说 Good night.。",
                      "按家里平时的方式道晚安，说一遍 See you in the morning.。"]),
        .init(id: "infant-clap", ageBand: .infant, kind: .activity, title: "拍拍手，停一下",
              goal: "用轻拍和停顿引导孩子留意声音和动作。", minutes: 2,
              phrases: [.init("Clap, clap.", "拍拍手。"), .init("All done.", "结束啦。")],
              steps: ["大人在孩子能看到的地方轻拍自己的手，说 Clap, clap.。",
                      "每次拍完都停一会儿，留意孩子是否想继续。不再有兴趣时说 All done.。"]),
        .init(id: "infant-cup", ageBand: .infant, kind: .activity, title: "小杯子躲哪里",
              goal: "把物品名字与再次出现的动作配在一起。", minutes: 2,
              phrases: [.init("A cup.", "一个杯子。"), .init("Here it is!", "在这儿呢！")],
              steps: ["大人拿一个空的轻便杯子给孩子看，说 A cup.。",
                      "在大人手里把杯子移到自己身侧，再移回孩子面前，说 Here it is!。"]),

        .init(id: "toddler-actions", ageBand: .toddler, kind: .course, title: "听指令做动作",
              goal: "尝试听懂两个常见动作。", minutes: 3,
              phrases: [.init("Stand up.", "站起来。"), .init("Sit down.", "坐下来。")],
              steps: ["选一块平整的地方。大人说 Stand up. 并示范站起来。",
                      "再说 Sit down. 并一起坐下。第二轮先说词，停一会儿再示范。"]),
        .init(id: "toddler-colors", ageBand: .toddler, kind: .course, title: "红色和蓝色",
              goal: "用家里的实物练习辨认两种颜色。", minutes: 3,
              phrases: [.init("It's red.", "它是红色的。"), .init("It's blue.", "它是蓝色的。")],
              steps: ["拿两件颜色分明的大物品，用短句给每件物品说一次颜色。",
                      "再说其中一句，等孩子指一指，或者由大人指给孩子看。"]),
        .init(id: "toddler-wash", ageBand: .toddler, kind: .scene, title: "洗小手",
              goal: "在真实洗手时练习一个请求和一个结束语。", minutes: 3,
              phrases: [.init("Wash your hands.", "洗洗手。"), .init("All clean!", "洗干净啦！")],
              steps: ["大人陪孩子在洗手前听一句 Wash your hands.。",
                      "照常用肥皂洗手并冲净，擦好后一起说 All clean!。"]),
        .init(id: "toddler-snack", ageBand: .toddler, kind: .scene, title: "点心时间",
              goal: "用熟悉的短句表示还想要或已经吃好了。", minutes: 3,
              phrases: [.init("More, please.", "请再给我一点。"), .init("I'm all done.", "我吃好了。")],
              steps: ["吃平常的点心时，用 More, please. 示范怎样表示还想要。",
                      "观察孩子用什么方式表示吃好了。收拾时，大人轻声重复 I'm all done.。"]),
        .init(id: "toddler-tidy", ageBand: .toddler, kind: .activity, title: "玩具回家",
              goal: "边收拾边听表示位置的短句。", minutes: 4,
              phrases: [.init("In the box.", "放到盒子里。"), .init("One more.", "再来一个。")],
              steps: ["选几件大玩具和一个容易够到的收纳盒，示范放一个并说 In the box.。",
                      "轮流选一件放进去，每次换人时说 One more.。"]),
        .init(id: "toddler-roll", ageBand: .toddler, kind: .activity, title: "轮流滚球",
              goal: "在轮流游戏里区分两个简短的提示。", minutes: 4,
              phrases: [.init("My turn.", "轮到我。"), .init("Your turn.", "轮到你。")],
              steps: ["和孩子面对面坐在地上，用一只较大的软球慢慢滚来滚去。",
                      "大人滚球前说 My turn.，球到孩子面前时说 Your turn.。"]),

        .init(id: "preschool-where", ageBand: .preschool, kind: .course, title: "它在哪里",
              goal: "练习用 on 和 under 描述位置。", minutes: 5,
              phrases: [.init("Where is it?", "它在哪里？"), .init("It's on the chair.", "它在椅子上。"),
                        .init("It's under the chair.", "它在椅子下面。")],
              steps: ["把一只玩偶放在椅子上或椅子下面，问 Where is it?，然后示范完整回答。",
                      "让孩子布置玩偶的位置，大人来猜，再交换问答。"]),
        .init(id: "preschool-weather", ageBand: .preschool, kind: .course, title: "窗外天气",
              goal: "用英文观察晴天和雨天。", minutes: 5,
              phrases: [.init("How's the weather?", "天气怎么样？"), .init("It's sunny.", "是晴天。"),
                        .init("It's rainy.", "在下雨。")],
              steps: ["一起从室内看窗外，先问 How's the weather?。用适合的词描述天气。",
                      "在纸上画太阳和雨滴，轮流选择一幅图并说出相应的句子。"]),
        .init(id: "preschool-clothes", ageBand: .preschool, kind: .scene, title: "出门穿什么",
              goal: "在出门前用简单英文提出选择。", minutes: 5,
              phrases: [.init("Which hat do you want?", "你想戴哪顶帽子？"), .init("I want this one.", "我想戴这顶。"),
                        .init("Here you go.", "给你。")],
              steps: ["选两顶适合当天天气的帽子，问 Which hat do you want?。",
                      "让孩子指一顶并试着用短句回答。递给孩子时说 Here you go.。"]),
        .init(id: "preschool-table", ageBand: .preschool, kind: .scene, title: "一起摆餐桌",
              goal: "练习开口请求和道谢。", minutes: 5,
              phrases: [.init("Can I have a spoon, please?", "请给我一个勺子，好吗？"),
                        .init("Here you go.", "给你。"), .init("Thank you.", "谢谢。")],
              steps: ["用轻便的餐具练习，大人先请求一个勺子，并在接到时道谢。",
                      "交换角色，让孩子选一句来请求、递给大人或道谢。"]),
        .init(id: "preschool-pretend", ageBand: .preschool, kind: .activity, title: "纸上小商店",
              goal: "通过扮演练习购物时的简短问答。", minutes: 6,
              phrases: [.init("What would you like?", "你想要什么？"), .init("An apple, please.", "请给我一个苹果。"),
                        .init("Here you are.", "给你。")],
              steps: ["在纸上分别画几个熟悉的水果，摆在桌上当作商品。",
                      "轮流当店员和顾客。试着在示范句里换一种水果。"]),
        .init(id: "preschool-tower", ageBand: .preschool, kind: .activity, title: "搭一座小塔",
              goal: "搭建时用短句说出和比较高度。", minutes: 6,
              phrases: [.init("My tower is tall.", "我的塔很高。"), .init("This tower is taller.", "这座塔更高。")],
              steps: ["在地垫上用大积木各搭一座低矮的小塔。大人先示范描述自己的塔。",
                      "把两座塔摆在一起，轮流指出较高的一座，再根据孩子的想法各添一块。"]),

        .init(id: "school-sequence", ageBand: .schoolAge, kind: .course, title: "把事情按顺序说",
              goal: "用 first、next 和 last 复述三个步骤。", minutes: 7,
              phrases: [.init("First, we fold the paper.", "首先，我们折纸。"),
                        .init("Next, we draw a circle.", "接着，我们画一个圆。"),
                        .init("Last, we color it in.", "最后，我们给它涂色。")],
              steps: ["一起拿纸和彩笔，按示范句做三个步骤。",
                      "收起示范句，让孩子用自己的方式复述。再选一件日常小事试试。"]),
        .init(id: "school-reason", ageBand: .schoolAge, kind: .course, title: "说出你的理由",
              goal: "用 because 给一个选择补上原因。", minutes: 7,
              phrases: [.init("Which game should we play?", "我们应该玩哪个游戏？"),
                        .init("Let's play this one because we can play together.", "玩这个吧，因为我们可以一起玩。")],
              steps: ["在两个熟悉的家庭游戏里选一个，大人先示范说理由。",
                      "请孩子给出自己的选择和理由，然后一起玩选好的游戏。"]),
        .init(id: "school-library", ageBand: .schoolAge, kind: .scene, title: "找一本想读的书",
              goal: "练习表达想找的主题和礼貌回答。", minutes: 6,
              phrases: [.init("I'm looking for a book about animals.", "我在找一本关于动物的书。"),
                        .init("Try this one.", "试试这本。"), .init("Thanks for your help.", "谢谢你的帮助。")],
              steps: ["用家里已有的几本书布置一个小图书馆，大人先演示怎么开口找书。",
                      "交换角色，请孩子说一个自己感兴趣的新主题，再练习道谢。"]),
        .init(id: "school-pack", ageBand: .schoolAge, kind: .scene, title: "出门前对清单",
              goal: "一起确认要带的物品和原因。", minutes: 6,
              phrases: [.init("Do we have everything?", "东西都带齐了吗？"),
                        .init("We still need our water bottles.", "我们还需要带水瓶。"),
                        .init("Now we're ready to go.", "现在可以出发了。")],
              steps: ["用三件当天要带的东西写一张短清单，一起检查包里有什么。",
                      "遇到还没装好的东西，就换一个词练习 We still need…，都齐了再说结束语。"]),
        .init(id: "school-map", ageBand: .schoolAge, kind: .activity, title: "给小玩偶指路",
              goal: "用方位句给搭档提供路线。", minutes: 8,
              phrases: [.init("Go straight.", "向前直走。"), .init("Turn left at the tree.", "在树旁左转。"),
                        .init("The park is on your right.", "公园在你右边。")],
              steps: ["在纸上画道路、树和公园，找一个小玩偶代表行人。",
                      "轮流说路线和移动玩偶。请搭档描述一个新的起点或目的地。"]),
        .init(id: "school-interview", ageBand: .schoolAge, kind: .activity, title: "家庭小采访",
              goal: "练习提出问题并根据回答追问。", minutes: 8,
              phrases: [.init("What was your favorite part of today?", "今天你最喜欢哪个时刻？"),
                        .init("What made it fun?", "是什么让它有趣？"),
                        .init("Thanks for telling me.", "谢谢你告诉我。")],
              steps: ["轮流做采访者和回答者，先用第一句问对方。",
                      "听完后选一个细节追问，最后用英语感谢对方。"])
    ]
}
