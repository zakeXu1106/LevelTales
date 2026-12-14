import CryptoKit
import Foundation

struct FamilyAudioManifest: Decodable {
    struct Page: Decodable {
        let pageNo: Int
        let sentenceStarts: [Double]?
    }

    struct Offline: Decodable {
        let until: Int
        let bytes: Int
        let sha256: String
        let pageStartFrames: [Int]
        let downloadUrl: String
    }

    let editionId: String
    let versionId: String
    let pages: [Page]
    let offline: Offline?
}

enum FamilyAudioCachePolicy {
    static let maxBytes = 96 * 1024 * 1024
    static let maxPages = 100
    static let maxLease: TimeInterval = 604_800

    static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func leaseEnd(serverEnd: Int, now: Date) -> Date? {
        let end = min(Date(timeIntervalSince1970: TimeInterval(serverEnd)), now.addingTimeInterval(maxLease))
        return end > now ? end : nil
    }

    static func leaseIsValid(since: Date, until: Date, now: Date) -> Bool {
        now >= since && now < until && (0...maxLease).contains(until.timeIntervalSince(since))
    }

    static func pageByteRanges(startFrames: [Int], totalBytes: Int, pageCount: Int) -> [Range<Int>]? {
        guard (1...maxPages).contains(pageCount), startFrames.count == pageCount, startFrames.first == 0,
              totalBytes > 0, totalBytes.isMultiple(of: 2), totalBytes <= maxBytes else { return nil }
        let endFrame = totalBytes / 2
        let bounds = startFrames + [endFrame]
        let pairs = zip(bounds, bounds.dropFirst())
        guard pairs.allSatisfy({ $0.0 >= 0 && $0.0 < $0.1 && $0.1 <= endFrame }) else { return nil }
        return pairs.map { ($0.0 * 2)..<($0.1 * 2) }
    }
}

/// Stores only synthesized assets, under the current authenticated device member scope.
struct FamilyAudioCache {
    struct Record: Codable {
        let edition: String
        let book: UUID
        let revision: UUID
        let label: String
        let mode: String?
        let voiceIds: [String]?
        let createdAt: Int?
        let sourceDigest: String
        let pageDigests: [String]
        let sentenceStarts: [[Double]]?
        var checkedAt: Date
        var validUntil: Date
    }

    private let root: URL
    private let files = FileManager.default
    private static let maxEditionsPerScope = 4

    init(root: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        self.root = root ?? (support ?? FileManager.default.temporaryDirectory)
            .appending(path: "PrivateFamilyAudioV1", directoryHint: .isDirectory)
    }

    func records(for book: VoiceBook, scope: String) -> [Record] {
        let current = allRecords(scope: scope)
        for (record, _) in current where record.book == book.id && record.revision != book.versionID {
            remove(edition: record.edition, scope: scope)
        }
        return current.map(\.0).filter { $0.book == book.id && $0.revision == book.versionID }
    }

    func completeRecord(edition: String, book: VoiceBook, scope: String) -> Record? {
        guard let folder = editionURL(edition, scope: scope), let record = readRecord(folder),
              record.edition == edition, record.book == book.id, record.revision == book.versionID,
              !book.pages.isEmpty, record.pageDigests.count == book.pages.count,
              FamilyAudioCachePolicy.leaseIsValid(since: record.checkedAt, until: record.validUntil, now: .now)
        else { return nil }
        for (index, digest) in record.pageDigests.enumerated() {
            let url = folder.appending(path: "\(index + 1).wav")
            guard VerifiedAudioFile.matches(url, digest: digest) else { return nil }
        }
        return record
    }

    func renew(edition: String, book: VoiceBook, scope: String, label: String, mode: String?, digest: String,
               pageCount: Int, checkedAt: Date, validUntil: Date, sentenceStarts: [[Double]]? = nil,
               voiceIds: [String]? = nil, createdAt: Int? = nil) throws -> Bool {
        guard FamilyAudioCachePolicy.leaseIsValid(since: checkedAt, until: validUntil, now: .now),
              let folder = editionURL(edition, scope: scope),
              let record = readRecord(folder), record.edition == edition,
              record.book == book.id, record.revision == book.versionID,
              record.sourceDigest == digest, record.pageDigests.count == pageCount else { return false }
        guard record.pageDigests.indices.allSatisfy({ index in
            (try? Self.digest(Data(contentsOf: folder.appending(path: "\(index + 1).wav"), options: .mappedIfSafe)))
                == record.pageDigests[index]
        }) else { return false }
        let renewed = Record(edition: edition, book: book.id, revision: book.versionID, label: label, mode: mode,
                             voiceIds: voiceIds ?? record.voiceIds, createdAt: createdAt ?? record.createdAt, sourceDigest: digest, pageDigests: record.pageDigests, sentenceStarts: sentenceStarts ?? record.sentenceStarts,
                             checkedAt: checkedAt, validUntil: validUntil)
        try writeRecord(renewed, folder: folder)
        return true
    }

    func store(_ wav: Data, manifest: FamilyAudioManifest.Offline, edition: String, book: VoiceBook,
               scope: String, label: String, mode: String?, checkedAt: Date, validUntil: Date,
               sentenceStarts: [[Double]]? = nil, voiceIds: [String]? = nil, createdAt: Int? = nil) throws {
        guard FamilyAudioCachePolicy.leaseIsValid(since: checkedAt, until: validUntil, now: .now),
              let folder = editionURL(edition, scope: scope),
              wav.count == manifest.bytes, wav.count <= FamilyAudioCachePolicy.maxBytes,
              Self.digest(wav) == manifest.sha256 else { throw invalid }
        let pcm = try VoicePCM(prefix: Data(wav.prefix(4_096)), maxDuration: nil)
        guard pcm.start + pcm.byteCount == wav.count,
              let ranges = FamilyAudioCachePolicy.pageByteRanges(
                startFrames: manifest.pageStartFrames, totalBytes: pcm.byteCount, pageCount: book.pages.count
              ) else { throw invalid }
        let scopeFolder = folder.deletingLastPathComponent()
        try protectedDirectory(root)
        var nonBackupRoot = root
        var policy = URLResourceValues()
        policy.isExcludedFromBackup = true
        try nonBackupRoot.setResourceValues(policy)
        try protectedDirectory(scopeFolder)
        let staging = scopeFolder.appending(path: ".incoming-" + UUID().uuidString, directoryHint: .isDirectory)
        try protectedDirectory(staging)
        defer { try? files.removeItem(at: staging) }
        var digests = [String]()
        for (index, range) in ranges.enumerated() {
            let page = pcm.wav(containing: wav[(pcm.start + range.lowerBound)..<(pcm.start + range.upperBound)])
            try page.write(to: staging.appending(path: "\(index + 1).wav"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            digests.append(Self.digest(page))
        }
        let record = Record(edition: edition, book: book.id, revision: book.versionID, label: label, mode: mode,
                            voiceIds: voiceIds, createdAt: createdAt, sourceDigest: manifest.sha256, pageDigests: digests, sentenceStarts: sentenceStarts,
                            checkedAt: checkedAt, validUntil: validUntil)
        try writeRecord(record, folder: staging)
        if files.fileExists(atPath: folder.path) { try files.removeItem(at: folder) }
        try files.moveItem(at: staging, to: folder)
        let retained = allRecords(scope: scope).filter { $0.0.edition != edition }
            .sorted { $0.0.checkedAt > $1.0.checkedAt }.dropFirst(Self.maxEditionsPerScope - 1)
        for (_, old) in retained { try? files.removeItem(at: old) }
    }

    func page(edition: String, page: Int, scope: String, now: Date = .now) -> URL? {
        guard let folder = editionURL(edition, scope: scope), let record = readRecord(folder),
              record.edition == edition else { return nil }
        guard FamilyAudioCachePolicy.leaseIsValid(since: record.checkedAt, until: record.validUntil, now: now) else {
            remove(edition: edition, scope: scope)
            return nil
        }
        guard (1...record.pageDigests.count).contains(page) else { return nil }
        let file = folder.appending(path: "\(page).wav")
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              Self.digest(data) == record.pageDigests[page - 1] else {
            remove(edition: edition, scope: scope)
            return nil
        }
        return file
    }

    func goodnight(edition: String, page number: Int, scope: String) -> Data? {
        guard let track = page(edition: edition, page: number, scope: scope),
              let clip = try? Data(contentsOf: track.deletingLastPathComponent().appending(path: "goodnight-\(number).wav")),
              clip.count <= 960_000, (try? VoicePCM(prefix: clip)) != nil else { return nil }
        return clip
    }

    func storeGoodnight(_ clip: Data, edition: String, page number: Int, scope: String) throws {
        guard let track = page(edition: edition, page: number, scope: scope),
              clip.count <= 960_000, (try? VoicePCM(prefix: clip)) != nil else { throw invalid }
        let file = track.deletingLastPathComponent().appending(path: "goodnight-\(number).wav")
        try clip.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func timing(edition: String, page: Int, scope: String) -> [Double] {
        guard let folder = editionURL(edition, scope: scope), let record = readRecord(folder),
              FamilyAudioCachePolicy.leaseIsValid(since: record.checkedAt, until: record.validUntil, now: .now),
              let starts = record.sentenceStarts, starts.indices.contains(page - 1) else { return [] }
        return starts[page - 1]
    }

    func remove(edition: String, scope: String) {
        guard let folder = editionURL(edition, scope: scope) else { return }
        try? files.removeItem(at: folder)
    }

    // Unknown legacy casts must fail closed when consent changes.
    func affectedEditions(voice: String, scope: String) -> [String] {
        allRecords(scope: scope).compactMap { record, _ in
            guard let ids = record.voiceIds, !ids.isEmpty else { return record.edition }
            return ids.contains(voice) ? record.edition : nil
        }
    }

    func removeAll() {
        try? files.removeItem(at: root)
    }

    private var invalid: VoiceFailure { VoiceFailure("家庭有声版未能安全保存到本机。") }

    private func allRecords(scope: String) -> [(Record, URL)] {
        guard FamilyAudioCachePolicy.validDigest(scope) else { return [] }
        let scopeURL = root.appending(path: scope, directoryHint: .isDirectory)
        let folders = (try? files.contentsOfDirectory(at: scopeURL, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            // A previous app process may have stopped before publishing this directory.
            if folder.lastPathComponent.hasPrefix(".incoming-") {
                try? files.removeItem(at: folder)
                return nil
            }
            guard let record = readRecord(folder), record.edition == folder.lastPathComponent,
                  FamilyAudioCachePolicy.leaseIsValid(since: record.checkedAt, until: record.validUntil, now: .now) else {
                try? files.removeItem(at: folder)
                return nil
            }
            return (record, folder)
        }
    }

    private func editionURL(_ edition: String, scope: String) -> URL? {
        guard FamilyAudioCachePolicy.validDigest(scope), FamilyAudioCachePolicy.validIdentifier(edition) else { return nil }
        return root.appending(path: scope, directoryHint: .isDirectory).appending(path: edition, directoryHint: .isDirectory)
    }

    private func protectedDirectory(_ directory: URL) throws {
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    }

    private func readRecord(_ folder: URL) -> Record? {
        guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              (1...FamilyAudioCachePolicy.maxPages).contains(record.pageDigests.count),
              record.pageDigests.allSatisfy(FamilyAudioCachePolicy.validDigest) else { return nil }
        return record
    }

    private func writeRecord(_ record: Record, folder: URL) throws {
        try JSONEncoder().encode(record).write(to: folder.appending(path: "manifest.json"),
                                              options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// Memoize only unchanged files. Playback still verifies each page on read.
enum VerifiedAudioFile {
    private final class Verified: @unchecked Sendable {
        let entries = NSCache<NSString, NSString>()
    }
    private static let verified = Verified()

    static func matches(_ bytes: Data, digest: String) -> Bool {
        !bytes.isEmpty && SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest
    }

    static func matches(_ url: URL, digest: String) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date, let size = attrs[.size] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber else { return false }
        let key = url.path as NSString
        let stamp = "\(inode)-\(size)-\(modified.timeIntervalSince1970)-\(digest)" as NSString
        if verified.entries.object(forKey: key) == stamp { return true }
        guard size.intValue > 0, size.intValue <= FamilyAudioCachePolicy.maxBytes,
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
              matches(bytes, digest: digest) else { return false }
        verified.entries.setObject(stamp, forKey: key)
        return true
    }
}
