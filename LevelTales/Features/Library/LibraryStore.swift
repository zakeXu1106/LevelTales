import Combine
import Foundation
import SwiftData

enum LibraryError: LocalizedError {
    case unavailable, invalidBook, immutableVersion

    var errorDescription: String? {
        switch self {
        case .unavailable: "家庭书库暂时无法打开。请检查设备可用空间并重新打开 App。"
        case .invalidBook: "这本绘本的文字、语言或版本信息不完整。"
        case .immutableVersion: "此版本已经确认，请为修改后的文字建立新版本。"
        }
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    private let container: ModelContainer?
    @Published private(set) var books: [LibraryBook] = []
    @Published private(set) var visits: [ReadingVisit] = []
    @Published private(set) var tasks: [LibraryPlanItem] = []
    @Published private(set) var family: LibraryFamily?
    @Published var message: String?
    private var context: ModelContext? { container?.mainContext }
    var ageMonths: Int? { family?.months(on: Date()) }
    var learningAgeBand: LearningAgeBand? {
        if let ageMonths { return LearningAgeBand(months: ageMonths) }
        return family?.onboardingAgeBand.flatMap(LearningAgeBand.init(rawValue:))
    }

    func saveAdventureProfile(name: String, ageBand: LearningAgeBand) {
        guard let family else { return }
        write { _ in
            family.nickname = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            family.onboardingAgeBand = ageBand.rawValue
            if let ageMonths, LearningAgeBand(months: ageMonths) != ageBand {
                family.referenceAge = nil
                family.referenceMonth = nil
            }
        }
    }

    init(inMemory: Bool = false, storageURL: URL? = nil) {
        do {
            let schema = Schema([LibraryFamily.self, LibraryBook.self, ReadingVisit.self, LibraryPlanItem.self])
            let configuration: ModelConfiguration
            if let storageURL {
                configuration = ModelConfiguration("FamilyLibrary", schema: schema, url: storageURL, cloudKitDatabase: .none)
            } else {
                configuration = ModelConfiguration("FamilyLibrary", schema: schema, isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
            }
            container = try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            container = nil
            message = LibraryError.unavailable.localizedDescription
            return
        }
        do {
            guard let context else { throw LibraryError.unavailable }
            let families = try context.fetch(FetchDescriptor<LibraryFamily>())
            if families.isEmpty { context.insert(LibraryFamily()) }
            let versions = Set(try context.fetch(FetchDescriptor<LibraryBook>()).map(\.versionID))
            for item in LibraryTemplate.originals + LibraryTemplate.adventures where !versions.contains(item.versionID) {
                context.insert(item.makeBook())
            }
            for item in ReadAlongBook.inventory where !versions.contains(item.versionID) {
                let book = LibraryBook(id: item.id, versionID: item.versionID, title: item.title,
                    language: item.language, minAgeMonths: item.ageBand == "0–3" ? 0 : 36,
                    maxAgeMonths: item.ageBand == "0–3" ? 35 : 71,
                    pages: item.pages.map { $0.text(language: item.language) }, category: item.category,
                    art: "garden", source: item.source, featured: true)
                book.seriesId = item.seriesId
                book.episodeNo = item.episodeNo
                context.insert(book)
            }
            try commit(context)
        } catch { message = error.localizedDescription }
    }

    private func commit(_ context: ModelContext) throws {
        do { try context.save() } catch { context.rollback(); throw error }
        message = nil
        books = try context.fetch(FetchDescriptor<LibraryBook>(sortBy: [SortDescriptor(\.title)]))
        visits = try context.fetch(FetchDescriptor<ReadingVisit>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))
        tasks = try context.fetch(FetchDescriptor<LibraryPlanItem>(sortBy: [SortDescriptor(\.addedAt)]))
        family = try context.fetch(FetchDescriptor<LibraryFamily>()).first
    }

    private func write(_ change: (ModelContext) -> Void) {
        guard let context else { message = LibraryError.unavailable.localizedDescription; return }
        change(context)
        do { try commit(context) } catch { message = error.localizedDescription }
    }

    func resetFamilyData() throws {
        guard let context else { throw LibraryError.unavailable }
        do {
            for visit in visits { context.delete(visit) }
            for task in tasks { context.delete(task) }
            for book in books {
                if book.featured {
                    book.shelvedAt = nil
                    book.preferredVoiceID = nil
                } else {
                    context.delete(book)
                }
            }
            guard let family else { throw LibraryError.unavailable }
            let fresh = LibraryFamily()
            family.id = fresh.id
            family.profileID = fresh.profileID
            family.nickname = fresh.nickname
            family.referenceMonth = nil
            family.referenceAge = nil
            family.onboardingAgeBand = nil
            try commit(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    func saveProfile(name: String, age: Int?, on date: Date = .now) {
        guard let family, age.map({ (0...240).contains($0) }) ?? true else { return }
        write { _ in
            family.nickname = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            family.referenceAge = age
            if let age { family.onboardingAgeBand = LearningAgeBand(months: age).rawValue }
            family.referenceMonth = age == nil ? nil : date
        }
    }

    func publishApproved(bookID: UUID, versionID: UUID, title: String, language: String,
                         minAgeMonths: Int, maxAgeMonths: Int, pages: [String], preferredVoiceID: String? = nil, topic: ReadAlongTopic? = nil, cloudOwner: String? = nil,
                         seriesId: UUID? = nil, episodeNo: Int? = nil) throws {
        guard let context else { throw LibraryError.unavailable }
        guard ["en-US", "zh-CN"].contains(language), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              minAgeMonths >= 0, maxAgeMonths >= minAgeMonths, !pages.isEmpty,
              pages.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw LibraryError.invalidBook }
        if let existing = books.first(where: { $0.versionID == versionID }) {
            let legacyCloudRestore = cloudOwner != nil && existing.cloudOwner == nil &&
                existing.minAgeMonths == 24 && existing.maxAgeMonths == 71
            guard existing.cloudOwner == nil || existing.cloudOwner == cloudOwner,
                  !existing.featured, existing.id == bookID, existing.title == title, existing.pages == pages,
                  existing.language == language,
                  legacyCloudRestore || (existing.minAgeMonths == minAgeMonths && existing.maxAgeMonths == maxAgeMonths)
            else { throw LibraryError.immutableVersion }
            if legacyCloudRestore {
                existing.minAgeMonths = minAgeMonths
                existing.maxAgeMonths = maxAgeMonths
            }
            for book in books where book.id == bookID && book.versionID != versionID { book.shelvedAt = nil }
            existing.shelvedAt = existing.shelvedAt ?? Date()
            existing.seriesId = seriesId ?? existing.seriesId
            existing.episodeNo = episodeNo ?? existing.episodeNo
            existing.cloudOwner = cloudOwner
            existing.preferredVoiceID = preferredVoiceID
            if let topic { existing.category = topic.rawValue }
        } else {
            guard !books.contains(where: { $0.id == bookID && $0.featured }) else { throw LibraryError.immutableVersion }
            let previousPosition = books.first(where: { $0.id == bookID && $0.shelvedAt != nil })?.shelvedAt
            for book in books where book.id == bookID { book.shelvedAt = nil }
            let book = LibraryBook(id: bookID, versionID: versionID, title: title, language: language,
                minAgeMonths: minAgeMonths, maxAgeMonths: maxAgeMonths, pages: pages, category: topic?.rawValue ?? "家庭创作",
                art: "storybook", source: "本机家庭创作 · 家长已确认此版本", featured: false, shelvedAt: previousPosition ?? Date())
            book.seriesId = seriesId
            book.episodeNo = episodeNo
            book.cloudOwner = cloudOwner
            book.preferredVoiceID = preferredVoiceID
            context.insert(book)
        }
        try commit(context)
    }

    func removeDownload(_ version: UUID, owner: String) throws {
        let client = FamilyVoiceClient.shared
        guard let context, let profile = family?.profileID, client.narrationCacheScope == owner,
              let book = books.first(where: { $0.versionID == version && $0.cloudOwner == owner && !$0.featured })
        else { return }
        client.removeDownloadedNarrations(for: book.readAlongVoiceBook)
        try ReadAlongApprovedAudio.removeDownload(book.approvedNarration)
        try ReadAlongDeviceAudio.removeDownload(profile: profile, book: book.id, version: version)
        try StoryIllustrationStore.removeReadAlong(in: .init(profile: profile, book: book.id, version: version))
        // Visits stay on this device so an authorized re-download can resume.
        context.delete(book)
        try commit(context)
    }

    func toggleShelf(_ book: LibraryBook) {
        write { _ in
            let adding = book.shelvedAt == nil
            for current in books where current.id == book.id { current.shelvedAt = nil }
            if adding { book.shelvedAt = .now }
        }
    }

    func plan(_ book: LibraryBook, scope: String? = nil, on date: Date = .now) {
        guard let family, !tasks.contains(where: { $0.profileID == family.profileID && $0.remoteScope == scope && $0.versionID == book.versionID &&
            Calendar.current.isDate($0.day, inSameDayAs: date) }) else { return }
        let task = LibraryPlanItem(profileID: family.profileID, versionID: book.versionID, date: date)
        task.remoteScope = scope
        task.remoteBookID = scope == nil ? nil : book.id
        write { $0.insert(task) }
    }

    func open(_ book: LibraryBook, scope: String? = nil, on date: Date = .now) -> ReadingVisit? {
        guard let family else { return nil }
        if let existing = visits.first(where: { $0.profileID == family.profileID && $0.remoteScope == scope && $0.versionID == book.versionID && $0.finishedAt == nil }) {
            return existing
        }
        let visit = ReadingVisit(profileID: family.profileID, versionID: book.versionID, date: date)
        visit.remoteScope = scope
        visit.remoteBookID = scope == nil ? nil : book.id
        visit.pageCount = book.pages.count
        write { $0.insert(visit) }
        return visits.first { $0.id == visit.id }
    }

    private static let growthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func growthDailySeconds(for visit: ReadingVisit) -> [String: Double] {
        guard let data = visit.growthDailySecondsData else { return [:] }
        return (try? JSONDecoder().decode([String: Double].self, from: data)) ?? [:]
    }

    func growthEvents(scope: String?) -> [LearningGrowthEvent] {
        guard let profileID = family?.profileID else { return [] }
        return visits.flatMap { visit -> [LearningGrowthEvent] in
            guard visit.profileID == profileID, visit.remoteScope == nil || visit.remoteScope == scope else { return [] }
            var events = growthDailySeconds(for: visit).compactMap { day, seconds -> LearningGrowthEvent? in
                guard seconds.isFinite, seconds > 0, let date = Self.growthDayFormatter.date(from: day) else { return nil }
                return LearningGrowthEvent(date: date, kind: .sharedReadingSeconds(seconds))
            }
            if let completed = visit.finishedAt {
                events.append(LearningGrowthEvent(date: completed, kind: .sharedBookCompleted))
            }
            return events
        }
    }

    func checkpoint(_ visit: ReadingVisit, page: Int, position: Double, elapsed: Double,
                    narrationEdition: String? = nil, finish: Bool = false, on date: Date = .now) {
        let count = visit.pageCount > 0 ? visit.pageCount : books.first(where: { $0.versionID == visit.versionID })?.pages.count ?? 0
        guard visit.finishedAt == nil, (0..<count).contains(page) else { return }
        write { _ in
            visit.page = page
            visit.position = position.isFinite ? max(0, position) : 0
            visit.narrationEdition = narrationEdition
            let seconds = elapsed.isFinite ? max(0, elapsed) : 0
            visit.activeSeconds += seconds
            if seconds > 0 {
                var days = growthDailySeconds(for: visit)
                let day = Self.growthDayFormatter.string(from: date)
                days[day, default: 0] += seconds
                if let data = try? JSONEncoder().encode(days) { visit.growthDailySecondsData = data }
            }
            visit.updatedAt = date
            if finish && page == count - 1 {
                visit.finishedAt = date
                for task in tasks where task.profileID == visit.profileID && task.remoteScope == visit.remoteScope && task.versionID == visit.versionID &&
                    Calendar.current.isDate(task.day, inSameDayAs: date) { task.finishedAt = date }
            }
        }
    }
}
