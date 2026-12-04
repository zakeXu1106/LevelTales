import CryptoKit
import Foundation

/// Stores operator-reviewed system speech for public, bundled stories only.
enum ReadAlongApprovedAudio {
    struct Manifest: Codable {
        struct Page: Codable {
            let number: Int
            let starts: [Double]
            let seconds: Double
            let sha256: String
        }
        let versionId: UUID
        let provider: String
        let model: String
        let voice: String
        let locale: String
        let releaseId: String
        let pages: [Page]

        func valid(for book: ReadAlongBook) -> Bool {
            versionId == book.versionID && provider == "cosyvoice" && locale == book.language &&
                FamilyAudioCachePolicy.validDigest(releaseId) && pages.count == book.pages.count &&
                pages.indices.allSatisfy { index in
                    let page = pages[index]
                    return page.number == index + 1 && FamilyAudioCachePolicy.validDigest(page.sha256) &&
                        page.seconds.isFinite && page.seconds > 0 && page.seconds <= 62 &&
                        page.starts.count == book.pages[index].sentences.count &&
                        ReadAlongTimeline.sentence(at: 0, starts: page.starts) == 0 &&
                        (page.starts.last ?? .infinity) < page.seconds
                }
        }
    }

    static let title = "设备旁白 · 温和女声"
    static let fallbackTitle = "临时设备朗读（音质较差）"
    private static let maxPageBytes = 3 * 1024 * 1024
    private static let cacheRoot = (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory).appending(path: "XiaoyaApprovedNarration", directoryHint: .isDirectory)

    static func hasEdition(_ revision: UUID) -> Bool {
        sources(revision).contains { manifest, folder in
            manifest.pages.allSatisfy { FileManager.default.fileExists(atPath: file($0.number, in: folder).path) }
        }
    }

    static func track(_ revision: UUID, page: Int) -> (URL, [Double])? {
        for (manifest, folder) in sources(revision) where manifest.pages.indices.contains(page) {
            let entry = manifest.pages[page]
            let url = file(entry.number, in: folder)
            guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe), valid(bytes, for: entry) else { continue }
            return (url, entry.starts)
        }
        return nil
    }

    static func duration(_ revision: UUID) -> Double? {
        sources(revision).first { manifest, folder in
            manifest.pages.allSatisfy { FileManager.default.fileExists(atPath: file($0.number, in: folder).path) }
        }?.0.pages.reduce(0) { $0 + $1.seconds }
    }

    @MainActor
    static func download(_ revision: UUID, client: FamilyVoiceClient = .shared) async throws {
        guard let book = ReadAlongBook.title(revision) else {
            throw VoiceFailure("这本绘本暂未提供可重新下载的设备旁白。")
        }
        guard client.connected else { throw VoiceFailure("请联网并由家长连接家庭服务后再重试。") }
        let path = "/read-along/device-narration/" + revision.uuidString.lowercased()
        let manifest = try await client.decode(Manifest.self, path + "/manifest")
        guard manifest.valid(for: book) else { throw VoiceFailure("旁白版本和绘本内容不匹配。") }
        let folder = cacheRoot.appending(path: revision.uuidString.lowercased())
        let destination = folder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: destination) } }
        for page in manifest.pages {
            let bytes = try await client.approvedDevicePage(path + "/\(page.number)", release: manifest.releaseId)
            guard valid(bytes, for: page) else { throw VoiceFailure("旁白文件校验失败，请重新下载。") }
            try bytes.write(to: file(page.number, in: destination), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        try Task.checkCancellation()
        try JSONEncoder().encode(manifest).write(to: destination.appending(path: "manifest.json"), options: .atomic)
        let pointer = folder.appending(path: "current")
        let existing = (try? String(contentsOf: pointer, encoding: .utf8)).flatMap(UUID.init(uuidString:))
        try destination.lastPathComponent.write(to: pointer, atomically: true, encoding: .utf8)
        published = true
        if let existing, existing.uuidString != destination.lastPathComponent {
            try? FileManager.default.removeItem(at: folder.appending(path: existing.uuidString))
        }
    }

    private static func sources(_ revision: UUID) -> [(Manifest, URL)] {
        guard let book = ReadAlongBook.title(revision) else { return [] }
        let id = revision.uuidString.lowercased()
        let folder = cacheRoot.appending(path: id)
        var candidates = [URL]()
        if let raw = try? String(contentsOf: folder.appending(path: "current"), encoding: .utf8),
           let active = UUID(uuidString: raw) { candidates.append(folder.appending(path: active.uuidString)) }
        if let bundled = Bundle.main.resourceURL {
            candidates.append(bundled.appending(path: "ReadAlongMedia/Approved/" + id))
        }
        return candidates.compactMap { location in
            guard let bytes = try? Data(contentsOf: location.appending(path: "manifest.json")), bytes.count <= 64 * 1024,
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: bytes), manifest.valid(for: book) else { return nil }
            return (manifest, location)
        }
    }

    private static func file(_ number: Int, in folder: URL) -> URL { folder.appending(path: "\(number).wav") }

    private static func valid(_ data: Data, for page: Manifest.Page) -> Bool {
        guard data.count <= maxPageBytes, let pcm = try? VoicePCM(prefix: data, maxDuration: 62),
              pcm.sampleRate == 24_000, pcm.start + pcm.byteCount <= data.count,
              abs(Double(pcm.byteCount) / Double(pcm.bytesPerSecond) - page.seconds) < 0.05 else { return false }
        let checksum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return checksum == page.sha256
    }
}
