import Foundation

/// Only an exact, licensed server version may be read. Remote text stays in memory.
struct OnlineBook: Decodable, Identifiable {
    struct Page: Decodable {
        let pageNo: Int
        let text: String
    }
    struct License: Decodable {
        let holder: String
        let source: String
        let canNarrate: Bool
        let endsAt: TimeInterval
    }

    let bookId: UUID
    let versionId: UUID
    let title: String
    let language: String
    let ageBand: String
    let pages: [Page]
    let categoryId: UUID?
    let familyApproved: Bool
    let status: String
    let origin: String
    let license: License?
    var id: UUID { versionId }

    var readable: Bool { isReadable(at: Date()) }

    func isReadable(at date: Date) -> Bool {
        if let license, date.timeIntervalSince1970 >= license.endsAt { return false }
        let approved = origin == "public" ? status == "published" && license != nil :
            origin == "private" && status == "approved" && familyApproved
        return approved && !pages.isEmpty && pages.enumerated().allSatisfy {
            $0.element.pageNo == $0.offset + 1 && !$0.element.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

}
