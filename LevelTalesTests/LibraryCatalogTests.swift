import Foundation
import XCTest
@testable import LevelTales

final class LibraryCatalogTests: XCTestCase {
    private func book(origin: String, status: String, approved: Bool = false,
                      licensed: Bool = false, pages: [Int] = [1, 2]) -> OnlineBook {
        OnlineBook(bookId: UUID(), versionId: UUID(), title: "Little Seed", language: "en",
                   ageBand: "24-47", pages: pages.map { .init(pageNo: $0, text: "Look at the seed.") },
                   categoryId: nil, familyApproved: approved, status: status, origin: origin,
                   license: licensed ? .init(holder: "Project", source: "Original", canNarrate: true, endsAt: 100) : nil)
    }

    func testTemplateMustBePublishedWithCurrentLicense() {
        let early = Date(timeIntervalSince1970: 99)
        let entry = book(origin: "public", status: "published", licensed: true)
        XCTAssertTrue(entry.isReadable(at: early))
        XCTAssertFalse(entry.isReadable(at: Date(timeIntervalSince1970: 100)))
        XCTAssertFalse(book(origin: "public", status: "withdrawn", approved: true, licensed: true).isReadable(at: early))
        XCTAssertFalse(book(origin: "public", status: "published").isReadable(at: early))
    }

    func testFamilyBookMustBeApprovedByThisFamily() {
        XCTAssertTrue(book(origin: "private", status: "approved", approved: true).readable)
        XCTAssertFalse(book(origin: "private", status: "approved", approved: false).readable)
        XCTAssertFalse(book(origin: "private", status: "draft", approved: true).readable)
        XCTAssertFalse(book(origin: "private", status: "approved", approved: true, licensed: true).readable)
    }

    func testReaderRejectsEmptyOrOutOfOrderPages() {
        for numbers in [[], [2], [1, 1], [1, 3], [2, 1]] as [[Int]] {
            XCTAssertFalse(book(origin: "private", status: "approved", approved: true, pages: numbers).readable)
        }
    }
}
