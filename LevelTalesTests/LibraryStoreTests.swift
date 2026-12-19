import Foundation
import XCTest
@testable import LevelTales

final class LibraryStoreTests: XCTestCase {
    @MainActor
    func testV14FamilyShelfAndVoiceSelectionReopenInPlaceAndAccountResetErasesThem() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("FamilyLibrary.store")
        let bookID = UUID()
        let versionID = UUID()
        let profile: UUID
        do {
            // These model fields are shared by V1.4 and the current FamilyLibrary schema.
            let old = LibraryStore(storageURL: database)
            profile = try XCTUnwrap(old.family?.profileID)
            old.saveProfile(name: "Pip", age: 42)
            try old.publishApproved(bookID: bookID, versionID: versionID, title: "Seed", language: "en-US",
                                    minAgeMonths: 24, maxAgeMonths: 60, pages: ["A seed."], preferredVoiceID: "fixture-voice")
            let book = try XCTUnwrap(old.books.first { $0.versionID == versionID })
            let visit = try XCTUnwrap(old.open(book))
            old.checkpoint(visit, page: 0, position: 0, elapsed: 1, narrationEdition: "fixture-edition")
        }
        let upgraded = LibraryStore(storageURL: database)
        XCTAssertNil(upgraded.message)
        XCTAssertEqual(upgraded.family?.profileID, profile)
        XCTAssertEqual(upgraded.family?.nickname, "Pip")
        let restored = try XCTUnwrap(upgraded.books.first { $0.versionID == versionID })
        XCTAssertNotNil(restored.shelvedAt)
        XCTAssertEqual(restored.preferredVoiceID, "fixture-voice")
        XCTAssertEqual(upgraded.visits.first?.narrationEdition, "fixture-edition")
        try upgraded.resetFamilyData()
        XCTAssertNotEqual(upgraded.family?.profileID, profile)
        XCTAssertEqual(upgraded.family?.nickname, "")
        XCTAssertFalse(upgraded.books.contains { $0.id == bookID })
        XCTAssertTrue(upgraded.visits.isEmpty)
    }

    @MainActor
    func testPlanAndReadingSessionAreIdempotentAndScopeBound() async throws {
        let store = LibraryStore(inMemory: true)
        XCTAssertNil(store.message)
        let book = try XCTUnwrap(store.books.first)
        let day = Date()
        store.plan(book, on: day)
        store.plan(book, on: day)
        store.plan(book, scope: "family-A", on: day)
        XCTAssertEqual(store.tasks.count, 2)

        let reading = try XCTUnwrap(store.open(book, on: day))
        store.checkpoint(reading, page: 1, position: 2.5, elapsed: 4, on: day)
        XCTAssertEqual(store.open(book, on: day)?.id, reading.id)
        XCTAssertEqual(reading.position, 2.5)
        XCTAssertNotEqual(store.open(book, scope: "family-A", on: day)?.id, reading.id)
        store.checkpoint(reading, page: 0, position: 0, elapsed: 1, finish: true, on: day)
        XCTAssertNil(reading.finishedAt)
        store.checkpoint(reading, page: book.pages.count - 1, position: 0, elapsed: 1, finish: true, on: day)
        store.checkpoint(reading, page: book.pages.count - 1, position: 0, elapsed: 99, finish: true, on: day)
        XCTAssertEqual(reading.activeSeconds, 6)
        XCTAssertEqual(store.tasks.filter { $0.finishedAt != nil }.count, 1)
        XCTAssertEqual(store.tasks.first { $0.remoteScope == nil }?.finishedAt, day)
        XCTAssertNotEqual(store.open(book, on: day)?.id, reading.id)
        store.toggleShelf(book)
        store.toggleShelf(book)
        XCTAssertEqual(store.visits.filter { $0.finishedAt != nil }.count, 1)
    }

    @MainActor
    func testPublishedVersionCannotChangeInPlaceAndReplacementKeepsShelfPosition() async throws {
        let store = LibraryStore(inMemory: true)
        let bookID = UUID()
        func publish(_ version: UUID, _ text: String) throws {
            try store.publishApproved(bookID: bookID, versionID: version, title: "Seed", language: "en-US",
                                      minAgeMonths: 24, maxAgeMonths: 47, pages: [text])
        }
        let version = UUID()
        try publish(version, "A small seed.")
        try publish(version, "A small seed.")
        XCTAssertThrowsError(try publish(version, "The seed grew."))
        let first = try XCTUnwrap(store.books.first { $0.versionID == version })
        let position = try XCTUnwrap(first.shelvedAt)
        try publish(UUID(), "The seed grew.")
        let shelved = store.books.filter { $0.id == bookID && $0.shelvedAt != nil }
        XCTAssertEqual(shelved.count, 1)
        XCTAssertEqual(shelved.first?.shelvedAt, position)
        XCTAssertNil(first.shelvedAt)
    }

    @MainActor
    func testAgeUsesCalendarMonthsAndKeepsProfileID() async throws {
        let store = LibraryStore(inMemory: true)
        let family = try XCTUnwrap(store.family)
        let id = family.profileID
        let calendar = Calendar(identifier: .gregorian)
        let reference = try XCTUnwrap(calendar.date(from: .init(year: 2025, month: 12, day: 31)))
        let following = try XCTUnwrap(calendar.date(from: .init(year: 2026, month: 1, day: 1)))
        store.saveProfile(name: "Sprout", age: 12, on: reference)
        XCTAssertEqual(family.months(on: following, calendar: calendar), 13)
        store.saveProfile(name: "", age: nil, on: following)
        XCTAssertNil(family.months(on: following, calendar: calendar))
        XCTAssertEqual(family.profileID, id)
    }

    @MainActor
    func testGrowthReadingKeepsDailyDurationsAndFamilyScope() async throws {
        let store = LibraryStore(inMemory: true)
        let book = try XCTUnwrap(store.books.first)
        let firstDay = Date(timeIntervalSince1970: 1_800_000_000)
        let secondDay = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: firstDay))
        let local = try XCTUnwrap(store.open(book, on: firstDay))
        let other = try XCTUnwrap(store.open(book, scope: "family-B", on: firstDay))
        local.activeSeconds = 90 // Legacy duration has no day-level provenance.
        store.checkpoint(local, page: 0, position: 0, elapsed: 10, on: firstDay)
        store.checkpoint(local, page: book.pages.count - 1, position: 0, elapsed: 20, finish: true, on: secondDay)
        store.checkpoint(other, page: 0, position: 0, elapsed: 40, on: secondDay)
        func seconds(_ scope: String?) -> [Double] {
            store.growthEvents(scope: scope).compactMap {
                if case .sharedReadingSeconds(let seconds) = $0.kind { return seconds }
                return nil
            }.sorted()
        }
        XCTAssertEqual(seconds(nil), [10, 20])
        XCTAssertEqual(seconds("family-A"), [10, 20])
        XCTAssertEqual(seconds("family-B"), [10, 20, 40])
        XCTAssertTrue(store.growthEvents(scope: nil).contains {
            if case .sharedBookCompleted = $0.kind { return $0.date == secondDay }
            return false
        })
    }
}

#if DEBUG
extension LibraryStoreTests {
    @MainActor
    func testPreviewShelfPersistsSeparatelyFromTheFamilyLibrary() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let normalURL = folder.appending(path: "FamilyLibrary.store")
        let scope = ProductScope(arguments: ["--local-preview"])
        let previewURL = folder.appending(path: try XCTUnwrap(scope.previewLibraryURL?.lastPathComponent))
        XCTAssertNotEqual(normalURL, previewURL)
        let version = UUID()
        do {
            let normal = LibraryStore(storageURL: normalURL)
            normal.saveProfile(name: "Pip", age: 40)
            let demo = LibraryStore(storageURL: previewURL)
            XCTAssertNotEqual(normal.family?.profileID, demo.family?.profileID)
            XCTAssertEqual(demo.family?.nickname, "")
            try demo.publishApproved(bookID: UUID(), versionID: version, title: "Sample", language: "en-US",
                                     minAgeMonths: 0, maxAgeMonths: 35, pages: ["A little bird."])
        }
        let original = LibraryStore(storageURL: normalURL)
        XCTAssertEqual(original.family?.nickname, "Pip")
        XCTAssertFalse(original.books.contains { $0.versionID == version })
        let reopened = LibraryStore(storageURL: previewURL)
        XCTAssertTrue(reopened.books.contains { $0.versionID == version && $0.shelvedAt != nil })
    }
}
#endif

extension LibraryStoreTests {
    @MainActor
    func testRecentListeningRequiresPlaybackAndPreservesCompletedVisit() throws {
        let store = LibraryStore(inMemory: true)
        let catalog = store.historyBooks(signedIn: false)
        let book = try XCTUnwrap(catalog.first)
        let visit = try XCTUnwrap(store.open(book))
        store.checkpoint(visit, page: 1, position: 0, elapsed: 30)
        XCTAssertTrue(store.recentListening(in: catalog).isEmpty)
        visit.listeningSeconds = 3
        visit.heardWholePage = true
        visit.lastHeardAt = .now
        visit.heardEdition = "device"
        store.checkpoint(visit, page: book.pages.count - 1, position: 0, elapsed: 0, finish: true)
        XCTAssertEqual(store.recentListening(in: catalog).first?.id, visit.id)
        XCTAssertTrue(store.recentListening(in: []).isEmpty)
        let replay = try XCTUnwrap(store.open(book))
        XCTAssertEqual(replay.page, 0)
        XCTAssertEqual(store.recentListening(in: catalog).first?.heardEdition, "device")
        replay.listeningSeconds = 11
        replay.lastHeardAt = Date().addingTimeInterval(1)
        XCTAssertEqual(store.recentListening(in: catalog).first?.id, replay.id)
        try store.resetFamilyData()
        XCTAssertTrue(store.recentListening(in: catalog).isEmpty)
    }

    @MainActor
    func testRaceDefaultsToFullEvenAfterQuickVisitAndKeepsSeparateProgress() throws {
        let store = LibraryStore(inMemory: true)
        let quick = try XCTUnwrap(store.books.first { $0.versionID == ReadAlongBook.trialVersion })
        let full = try XCTUnwrap(store.books.first { $0.versionID == ReadAlongBook.fullRaceVersion })
        func visibleRace() -> [UUID] {
            store.playableReadAlongBooks(signedIn: false).map(\.versionID).filter {
                ReadAlongBook.shelfVersion(for: $0) == quick.versionID
            }
        }
        XCTAssertEqual(visibleRace(), [full.versionID])
        let first = try XCTUnwrap(store.open(quick))
        store.checkpoint(first, page: 3, position: 1, elapsed: 1)
        XCTAssertEqual(visibleRace(), [full.versionID])
        let second = try XCTUnwrap(store.open(full))
        store.checkpoint(second, page: 14, position: 1, elapsed: 1)
        XCTAssertEqual(visibleRace(), [full.versionID])
        XCTAssertEqual(store.raceBook(fullLength: false, signedIn: false)?.versionID, quick.versionID)
        XCTAssertEqual(store.open(quick)?.page, 3)
        XCTAssertEqual(store.open(full)?.page, 14)
    }

    @MainActor
    func testEarlierFavoriteSurvivesWithoutExpandingCuratedShelf() throws {
        let store = LibraryStore(inMemory: true)
        let old = try XCTUnwrap(store.books.first {
            $0.isOriginalReadAlong && !ReadAlongBook.shelfVersions.contains(ReadAlongBook.shelfVersion(for: $0.versionID))
        })
        XCTAssertEqual(store.playableReadAlongBooks(signedIn: true).filter(\.isOriginalReadAlong).count, 12)
        XCTAssertEqual(store.playableReadAlongBooks(signedIn: false).filter(\.isOriginalReadAlong).count, 3)
        store.toggleShelf(old)
        let visible = store.playableReadAlongBooks(signedIn: true)
        XCTAssertFalse(visible.contains { $0.versionID == old.versionID })
        XCTAssertNotNil(old.shelvedAt)
        XCTAssertEqual(visible.filter { ReadAlongBook.shelfVersions.contains(ReadAlongBook.shelfVersion(for: $0.versionID)) }.count, 12)
        XCTAssertFalse(store.playableReadAlongBooks(signedIn: false).contains { $0.versionID == old.versionID })
    }
}
