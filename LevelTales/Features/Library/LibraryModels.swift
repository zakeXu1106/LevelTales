import Foundation
import SwiftData

@Model
final class LibraryBook {
    @Attribute(.unique) var versionID: UUID
    var id: UUID
    var title: String
    var language: String
    var minAgeMonths: Int
    var maxAgeMonths: Int
    var pages: [String]
    var category: String
    var art: String
    var source: String
    var featured: Bool
    var cloudOwner: String?
    var preferredVoiceID: String?
    var shelvedAt: Date?
    var seriesId: UUID?
    var episodeNo: Int?

    init(id: UUID, versionID: UUID, title: String, language: String, minAgeMonths: Int,
         maxAgeMonths: Int, pages: [String], category: String, art: String, source: String,
         featured: Bool, shelvedAt: Date? = nil) {
        self.id = id
        self.versionID = versionID
        self.title = title
        self.language = language
        self.minAgeMonths = minAgeMonths
        self.maxAgeMonths = maxAgeMonths
        self.pages = pages
        self.category = category
        self.art = art
        self.source = source
        self.featured = featured
        self.shelvedAt = shelvedAt
    }

    var ageLabel: String {
        maxAgeMonths == Int.max ? "\(minAgeMonths) 月龄以上" : "\(minAgeMonths)–\(maxAgeMonths) 月龄"
    }

    var languageLabel: String { language.hasPrefix("zh") ? "中文" : "English" }
}

@Model
final class LibraryFamily {
    @Attribute(.unique) var key: String
    var id: UUID
    var profileID: UUID
    var nickname: String
    var referenceAge: Int?
    var referenceMonth: Date?
    var onboardingAgeBand: Int?

    init() {
        key = "localFamily"
        id = UUID()
        profileID = UUID()
        nickname = ""
    }

    func months(on date: Date, calendar: Calendar = .current) -> Int? {
        guard let referenceAge, let referenceMonth,
              let from = calendar.dateInterval(of: .month, for: referenceMonth)?.start,
              let to = calendar.dateInterval(of: .month, for: date)?.start else { return nil }
        return max(0, referenceAge + (calendar.dateComponents([.month], from: from, to: to).month ?? 0))
    }
}

@Model
final class ReadingVisit {
    @Attribute(.unique) var id: UUID
    var profileID: UUID
    var versionID: UUID
    var remoteScope: String?
    var remoteBookID: UUID?
    var pageCount = 0
    var page: Int
    var position: Double
    var narrationEdition: String?
    var growthDailySecondsData: Data?
    var activeSeconds: Double
    // Optional for stores created before audio and screen time were distinguished.
    var listeningSeconds: Double?
    var lastHeardAt: Date?
    var heardWholePage: Bool?
    var audioFinished: Bool?
    var heardEdition: String?
    var startedAt: Date
    var updatedAt: Date
    var finishedAt: Date?

    init(profileID: UUID, versionID: UUID, date: Date) {
        id = UUID()
        self.profileID = profileID
        self.versionID = versionID
        page = 0
        position = 0
        listeningSeconds = 0
        activeSeconds = 0
        startedAt = date
        updatedAt = date
    }
}

@Model
final class LibraryPlanItem {
    @Attribute(.unique) var id: UUID
    var profileID: UUID
    var versionID: UUID
    var remoteScope: String?
    var remoteBookID: UUID?
    var day: Date
    var addedAt: Date
    var finishedAt: Date?

    init(profileID: UUID, versionID: UUID, date: Date) {
        id = UUID()
        self.profileID = profileID
        self.versionID = versionID
        day = Calendar.current.startOfDay(for: date)
        addedAt = date
    }
}

struct LibraryTemplate {
    let id: UUID
    let versionID: UUID
    let title: String
    let locale: String
    let pages: [String]

    static let breakfast = LibraryTemplate(
        id: UUID(uuidString: "31E74A08-7442-47AE-B067-D2D73B709903")!,
        versionID: UUID(uuidString: "31E74A08-7442-47AE-B067-D2D73B709913")!,
        title: "主人公的早餐", locale: "en-US",
        pages: ["Here is a cup.", "Water, please. Here you are!", "We share our breakfast."]
    )

    static let park = LibraryTemplate(
        id: UUID(uuidString: "31E74A08-7442-47AE-B067-D2D73B709904")!,
        versionID: UUID(uuidString: "31E74A08-7442-47AE-B067-D2D73B709914")!,
        title: "主人公的公园", locale: "en-US", pages: BreakfastLevel.parkStory.storyPages
    )

    static let rain = LibraryTemplate(
        id: UUID(uuidString: "31E74A08-7442-47AE-B067-D2D73B709905")!,
        versionID: UUID(uuidString: "31E74A08-7442-47AE-B067-D2D73B709915")!,
        title: "主人公的雨天", locale: "en-US", pages: BreakfastLevel.rainStory.storyPages
    )

    static let adventures = [breakfast, park, rain]

    static func adventureStory(for level: BreakfastLevel) -> LibraryTemplate? {
        switch level {
        case .story: breakfast
        case .parkStory: park
        case .rainStory: rain
        default: nil
        }
    }

    static let originals = [
        LibraryTemplate(
            id: UUID(uuidString: "31E74A08-7442-47AE-B067-D2D73B709901")!,
            versionID: UUID(uuidString: "31E74A08-7442-47AE-B067-D2D73B709911")!,
            title: "Pip and the Little Seed", locale: "en-US",
            pages: ["Pip found a tiny seed beside the garden path. She tucked it into the soft brown earth.",
                    "Each morning Pip brought a little water. One day, a green leaf peeked out to greet her.",
                    "At last, a bright flower opened in the sun. A butterfly landed, and Pip sat beside her new friend."]),
        LibraryTemplate(
            id: UUID(uuidString: "31E74A08-7442-47AE-B067-D2D73B709902")!,
            versionID: UUID(uuidString: "31E74A08-7442-47AE-B067-D2D73B709912")!,
            title: "小皮和小种子", locale: "zh-CN",
            pages: ["小皮在花园的小路旁找到一颗小小的种子。她把它轻轻埋进松软的泥土里。",
                    "每天早晨，小皮都提来一点水。有一天，一片绿叶从泥土里探出头，向她问好。",
                    "终于，一朵亮黄色的花在阳光里打开了。一只蝴蝶落下来，小皮坐在这位新朋友身边。"])
    ]

    func makeBook() -> LibraryBook {
        let isAdventure = Self.adventures.contains { $0.id == id }
        return LibraryBook(id: id, versionID: versionID, title: title, language: locale, minAgeMonths: isAdventure ? 0 : 24,
                    maxAgeMonths: isAdventure ? Int.max : 71, pages: pages,
                    category: isAdventure ? "英语冒险" : "自然观察",
                    art: "garden", source: "小芽英语原创 · 家庭共读与旁白许可", featured: !isAdventure)
    }
}
