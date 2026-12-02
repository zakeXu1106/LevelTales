import Foundation
import SwiftData

@Model
final class StoredStoryDraft {
    @Attribute(.unique) var bookID: UUID
    var profileID: UUID
    var updated: Date
    var payload: Data

    init(bookID: UUID, profileID: UUID, payload: Data) {
        self.bookID = bookID
        self.profileID = profileID
        self.payload = payload
        updated = .now
    }
}

@MainActor
final class StoryDraftStorage: StoryDraftRepository {
    private let container: ModelContainer
    private let profileID: UUID
    private var context: ModelContext { container.mainContext }

    init(profileID: UUID) throws {
        self.profileID = profileID
        let schema = Schema([StoredStoryDraft.self])
        let config = ModelConfiguration("FamilyStoryDrafts", schema: schema, cloudKitDatabase: .none)
        container = try ModelContainer(for: schema, configurations: [config])
    }

    func load() throws -> [StoryDraft] {
        let owner = profileID
        let query = FetchDescriptor<StoredStoryDraft>(predicate: #Predicate { $0.profileID == owner },
                                                       sortBy: [SortDescriptor(\.updated, order: .reverse)])
        return try context.fetch(query).map { try JSONDecoder().decode(StoryDraft.self, from: $0.payload) }
    }

    func removeAll() throws {
        let owner = profileID
        let query = FetchDescriptor<StoredStoryDraft>(predicate: #Predicate { $0.profileID == owner })
        for row in try context.fetch(query) { context.delete(row) }
        do { try context.save() } catch { context.rollback(); throw error }
    }

    func save(_ draft: StoryDraft) throws {
        let book = draft.bookID
        let owner = profileID
        let query = FetchDescriptor<StoredStoryDraft>(predicate: #Predicate { $0.bookID == book && $0.profileID == owner })
        let data = try JSONEncoder().encode(draft)
        if let row = try context.fetch(query).first {
            row.payload = data
            row.updated = .now
        } else {
            context.insert(StoredStoryDraft(bookID: book, profileID: owner, payload: data))
        }
        do { try context.save() } catch { context.rollback(); throw error }
    }
}
