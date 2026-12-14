import CryptoKit
import Foundation
import XCTest
@testable import LevelTales

final class FamilyAudioCacheTests: XCTestCase {
    func testDownloadedPageIsVerifiedBeforeItReplacesAnExistingFile() {
        let original = Data([1, 2, 3])
        XCTAssertTrue(VerifiedAudioFile.matches(original, digest: digest(original)))
        XCTAssertFalse(VerifiedAudioFile.matches(Data([1, 2, 4]), digest: digest(original)))
        XCTAssertFalse(VerifiedAudioFile.matches(Data(), digest: digest(Data())))
    }

    func testOnlineCatalogDistinguishesFinishedPendingAndWithdrawnEditions() {
        let catalog = FamilyNarrationCatalog(ready: ["usable"], making: "new")
        XCTAssertEqual(catalog.availability("usable"), .download)
        XCTAssertEqual(catalog.availability("new"), .making)
        XCTAssertEqual(catalog.availability("withdrawn"), .unavailable)
    }

    @MainActor
    func testTimeoutPreservesLeaseButAuthAndCertificateFailuresDoNot() async {
        XCTAssertTrue(FamilyVoiceClient.transportUnavailable(URLError(.timedOut)))
        XCTAssertFalse(FamilyVoiceClient.transportUnavailable(URLError(.cancelled)))
        XCTAssertFalse(FamilyVoiceClient.transportUnavailable(URLError(.userAuthenticationRequired)))
        XCTAssertFalse(FamilyVoiceClient.transportUnavailable(URLError(.serverCertificateUntrusted)))
        XCTAssertFalse(FamilyVoiceClient.transportUnavailable(VoiceFailure("已停用")))
    }

    @MainActor
    func testVerifiedMigrationResumesOfflineWithoutSharingWithOtherMembers() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let book = UUID(), version = UUID()
        let legacy = "xiaoya.family.edition|family|" + book.uuidString + "|" + version.uuidString
        defaults.set("edition", forKey: legacy)
        defaults.set(["job": "id"], forKey: legacy + "|pending")
        func key(_ member: String, family: String = "", pending: Bool = false) -> String {
            FamilyVoiceClient.referenceKey(book, version, pending: pending, member: member,
                                           family: family, defaults: defaults)
        }
        XCTAssertNil(defaults.object(forKey: key("A")))
        XCTAssertEqual(defaults.string(forKey: key("A", family: "family")), "edition")
        XCTAssertEqual(defaults.string(forKey: key("A")), "edition")
        XCTAssertNil(defaults.object(forKey: key("B", family: "family")))
        let pending = key("A", family: "family", pending: true)
        XCTAssertEqual(defaults.dictionary(forKey: pending)?["job"] as? String, "id")
        defaults.removeObject(forKey: pending)
        XCTAssertNil(defaults.object(forKey: key("A", family: "family", pending: true)))
    }

    func testLeaseNeverExtendsServerDeadlineAndRejectsClockRollback() {
        let issuedAt = Date(timeIntervalSince1970: 1_000)
        let consentExpiry = Date(timeIntervalSince1970: 1_120)
        XCTAssertEqual(FamilyAudioCachePolicy.leaseEnd(serverEnd: 1_120, now: issuedAt), consentExpiry)
        XCTAssertEqual(FamilyAudioCachePolicy.leaseEnd(serverEnd: 999_999, now: issuedAt),
                       issuedAt.addingTimeInterval(604_800))
        let limit = issuedAt.addingTimeInterval(604_800)
        XCTAssertTrue(FamilyAudioCachePolicy.leaseIsValid(since: issuedAt, until: limit, now: limit.addingTimeInterval(-1)))
        XCTAssertFalse(FamilyAudioCachePolicy.leaseIsValid(since: issuedAt, until: limit, now: limit))
        XCTAssertNil(FamilyAudioCachePolicy.leaseEnd(serverEnd: 999, now: issuedAt))
        XCTAssertFalse(FamilyAudioCachePolicy.leaseIsValid(
            since: issuedAt, until: consentExpiry, now: issuedAt.addingTimeInterval(-1)
        ))
        XCTAssertTrue(FamilyAudioCachePolicy.leaseIsValid(
            since: issuedAt, until: consentExpiry, now: issuedAt.addingTimeInterval(119)
        ))
        XCTAssertFalse(FamilyAudioCachePolicy.leaseIsValid(since: issuedAt, until: consentExpiry, now: consentExpiry))
    }

    @MainActor
    func testInterruptedSystemAudioResumesOnlyVerifiedPagesAndPublishesAtomically() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var wav = makeWAV()
        // Approved releases use 24 kHz mono PCM, unlike the 16 kHz family fixture.
        wav.replaceSubrange(24..<32, with: [192, 93, 0, 0, 128, 187, 0, 0])
        let pages = (1...3).map { number in
            ReadAlongApprovedAudio.Manifest.Page(number: number, starts: [0], seconds: 0.002,
                                                sha256: digest(wav), format: nil)
        }
        let manifest = ReadAlongApprovedAudio.Manifest(versionId: UUID(), provider: "cosyvoice", model: "test",
            voice: "test", locale: "en-US", releaseId: digest(wav), pages: pages)
        do {
            try await ReadAlongApprovedAudio.install(manifest, in: root) { page in
                if page.number == 3 { throw CancellationError() }
                return wav
            }
            XCTFail("Partial release was accepted")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "current").path))
        try Data([0]).write(to: root.appending(path: ".partial/2.wav"))
        var fetched = [Int]()
        try await ReadAlongApprovedAudio.install(manifest, in: root) { page in
            fetched.append(page.number)
            return wav
        }
        XCTAssertEqual(fetched, [2, 3])
        let release = try String(contentsOf: root.appending(path: "current"), encoding: .utf8)
        for number in 1...3 {
            XCTAssertEqual(try Data(contentsOf: root.appending(path: release + "/\(number).wav")), wav)
        }
    }

    func testPageRangesUseExactSamplesAndRejectInvalidPageBounds() {
        XCTAssertEqual(FamilyAudioCachePolicy.pageByteRanges(startFrames: [0, 17, 41], totalBytes: 100, pageCount: 3),
                       [0..<34, 34..<82, 82..<100])
        for frames in [[0, 17], [0, 41, 41], [1, 17, 41], [0, 17, 51], [0, -1, 41], [0, 1, Int.max]] {
            XCTAssertNil(FamilyAudioCachePolicy.pageByteRanges(startFrames: frames, totalBytes: 100, pageCount: 3))
        }
    }

    func testCompleteCacheSurvivesReopenAndStaysScopedToItsMemberAndBookVersion() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FamilyAudioCache(root: root)
        let book = makeBook()
        let scope = String(repeating: "a", count: 64)
        let other = String(repeating: "b", count: 64)
        let now = Date.now
        let wav = makeWAV()
        let manifest = makeManifest(wav: wav, digest: digest(wav))

        try cache.store(wav, manifest: manifest, edition: "edition", book: book,
                        scope: scope, label: "爸爸", mode: "fixture", checkedAt: now,
                        validUntil: now.addingTimeInterval(3_600), sentenceStarts: [[0, 0.0005], [0]])

        let reopened = FamilyAudioCache(root: root)
        XCTAssertEqual(reopened.records(for: book, scope: scope).first?.label, "爸爸")
        XCTAssertEqual(reopened.timing(edition: "edition", page: 1, scope: scope), [0, 0.0005])
        XCTAssertTrue(reopened.timing(edition: "edition", page: 1, scope: other).isEmpty)
        XCTAssertTrue(reopened.records(for: book, scope: other).isEmpty)
        XCTAssertNil(reopened.page(edition: "/../edition", page: 1, scope: scope))
        for page in 1...book.pages.count {
            let path = try XCTUnwrap(reopened.page(edition: "edition", page: page, scope: scope))
            let payload = try Data(contentsOf: path)
            let parsed = try VoicePCM(prefix: payload)
            let expected = page == 1 ? (44..<78) : (78..<144)
            XCTAssertEqual(payload.subdata(in: parsed.start..<(parsed.start + parsed.byteCount)), wav.subdata(in: expected))
        }

        let revised = VoiceBook(id: book.id, versionID: UUID(), title: book.title, locale: book.locale,
                                ageMonths: book.ageMonths, pages: book.pages)
        XCTAssertTrue(reopened.records(for: revised, scope: scope).isEmpty)
        XCTAssertNil(reopened.page(edition: "edition", page: 1, scope: scope))
    }

    func testBadDigestFailsWithoutPublishingAndTamperingInvalidatesCompleteCopy() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FamilyAudioCache(root: root)
        let book = makeBook()
        let scope = String(repeating: "a", count: 64)
        let now = Date.now
        let until = now.addingTimeInterval(60)
        let wav = makeWAV()
        let invalid = makeManifest(wav: wav, digest: String(repeating: "0", count: 64))
        XCTAssertThrowsError(try cache.store(wav, manifest: invalid, edition: "edition", book: book,
                                             scope: scope, label: "爸爸", mode: "fixture", checkedAt: now, validUntil: until))
        XCTAssertTrue(cache.records(for: book, scope: scope).isEmpty)

        let valid = makeManifest(wav: wav, digest: digest(wav))
        try cache.store(wav, manifest: valid, edition: "edition", book: book,
                        scope: scope, label: "爸爸", mode: "fixture", checkedAt: now, validUntil: until)
        XCTAssertNotNil(cache.completeRecord(edition: "edition", book: book, scope: scope))
        let last = try XCTUnwrap(cache.page(edition: "edition", page: 2, scope: scope))
        try Data([4, 5, 6]).write(to: last)
        XCTAssertNil(cache.completeRecord(edition: "edition", book: book, scope: scope))
        let first = try XCTUnwrap(cache.page(edition: "edition", page: 1, scope: scope))
        try Data([1, 2, 3]).write(to: first)
        XCTAssertNil(cache.page(edition: "edition", page: 1, scope: scope))
        XCTAssertNil(cache.page(edition: "edition", page: 2, scope: scope))
    }

    func testRevokingOneVoiceDropsSoloMixedAndUnknownButKeepsOtherFamilyVoices() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FamilyAudioCache(root: root)
        let book = makeBook()
        let scope = String(repeating: "a", count: 64)
        let wav = makeWAV()
        let now = Date.now
        let casts = ["solo": ["a"], "mixed": ["a", "b"], "other": ["b"], "unknown": []]
        for (id, cast) in casts {
            try cache.store(wav, manifest: makeManifest(wav: wav, digest: digest(wav)), edition: id,
                            book: book, scope: scope, label: "Family", mode: "fixture", checkedAt: now,
                            validUntil: now.addingTimeInterval(60), voiceIds: cast)
        }
        let targets = cache.affectedEditions(voice: "a", scope: scope)
        XCTAssertEqual(Set(targets), ["solo", "mixed", "unknown"])
        for id in targets { cache.remove(edition: id, scope: scope) }
        XCTAssertEqual(cache.records(for: book, scope: scope).map(\.edition), ["other"])
    }

    func testExplicitInvalidationClearsBookAndAllPages() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FamilyAudioCache(root: root)
        let book = makeBook()
        let scope = String(repeating: "a", count: 64)
        let now = Date.now
        let wav = makeWAV()
        try cache.store(wav, manifest: makeManifest(wav: wav, digest: digest(wav)), edition: "edition", book: book,
                        scope: scope, label: "爸爸", mode: "fixture", checkedAt: now,
                        validUntil: now.addingTimeInterval(60))
        cache.removeAll()
        XCTAssertTrue(cache.records(for: book, scope: scope).isEmpty)
        XCTAssertNil(cache.page(edition: "edition", page: 1, scope: scope))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testGoodnightClipUsesEditionScopeAndIsPurgedWithItsAudio() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FamilyAudioCache(root: root)
        let book = makeBook()
        let scope = String(repeating: "a", count: 64)
        let other = String(repeating: "b", count: 64)
        let wav = makeWAV()
        let now = Date.now
        try cache.store(wav, manifest: makeManifest(wav: wav, digest: digest(wav)), edition: "edition", book: book,
                        scope: scope, label: "爸爸", mode: "fixture", checkedAt: now, validUntil: now.addingTimeInterval(60))
        try cache.storeGoodnight(wav, edition: "edition", page: 1, scope: scope)
        XCTAssertEqual(cache.goodnight(edition: "edition", page: 1, scope: scope), wav)
        XCTAssertNil(cache.goodnight(edition: "edition", page: 1, scope: other))
        XCTAssertNil(cache.goodnight(edition: "edition", page: 2, scope: scope))
        cache.remove(edition: "edition", scope: scope)
        XCTAssertNil(cache.goodnight(edition: "edition", page: 1, scope: scope))
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    private func makeBook() -> VoiceBook {
        VoiceBook(id: UUID(), versionID: UUID(), title: "Test", locale: "en-US", ageMonths: 36, pages: ["One", "Two"])
    }

    private func makeWAV() -> Data {
        Data([82, 73, 70, 70, 136, 0, 0, 0, 87, 65, 86, 69, 102, 109, 116, 32,
              16, 0, 0, 0, 1, 0, 1, 0, 128, 62, 0, 0, 0, 125, 0, 0,
              2, 0, 16, 0, 100, 97, 116, 97, 100, 0, 0, 0] + Array(UInt8(0)..<100))
    }

    private func makeManifest(wav: Data, digest: String) -> FamilyAudioManifest.Offline {
        FamilyAudioManifest.Offline(until: 10_000, bytes: wav.count, sha256: digest, pageStartFrames: [0, 17],
                                    downloadUrl: "/v1/editions/edition/download")
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
