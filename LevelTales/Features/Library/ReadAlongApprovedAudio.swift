import CryptoKit
import Foundation

/// Verifies bundled audio and keeps downloaded stories scoped to the signed-in member.
enum ReadAlongApprovedAudio {
    struct Manifest: Codable {
        struct Page: Codable {
            let number: Int
            let starts: [Double]
            let seconds: Double
            let sha256: String
            let format: String?
            var fileExtension: String { format == "aac" ? "m4a" : "wav" }
        }
        let versionId: UUID
        let provider: String
        let model: String
        let voice: String
        let locale: String
        let releaseId: String
        let pages: [Page]

        func valid(revision: UUID, language: String, sentenceCounts: [Int]) -> Bool {
            versionId == revision && provider == "cosyvoice" && locale == language &&
                FamilyAudioCachePolicy.validDigest(releaseId) && pages.count == sentenceCounts.count &&
                pages.indices.allSatisfy { index in
                    let page = pages[index]
                    return page.number == index + 1 && FamilyAudioCachePolicy.validDigest(page.sha256) &&
                        (page.format == nil || page.format == "aac" || page.format == "wav") &&
                        page.seconds.isFinite && page.seconds > 0 && page.seconds <= 62 &&
                        page.starts.count == sentenceCounts[index] &&
                        ReadAlongTimeline.sentence(at: 0, starts: page.starts) == 0 &&
                        (page.starts.last ?? .infinity) < page.seconds
                }
        }
    }

    static let title = "设备旁白 · 温和女声"
    static let missingTitle = "高质量旁白待下载"
    static let fallbackTitle = "临时设备朗读（音质较差）"
    private static let maxPageBytes = 3 * 1024 * 1024
    private static let cacheRoot = (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory).appending(path: "XiaoyaApprovedNarration", directoryHint: .isDirectory)

    struct Story {
        let version: UUID
        let language: String
        let sentenceCounts: [Int]
        var cacheScope: String? = nil

        init(version: UUID, language: String = "", pages: [String] = [], cacheScope: String? = nil) {
            self.version = version
            if let original = ReadAlongBook.title(version) {
                self.language = original.language
                self.sentenceCounts = original.pages.map { $0.sentences.count }
            } else {
                self.language = language
                self.sentenceCounts = pages.map { ReadAlongTimeline.sentences($0).count }
                self.cacheScope = cacheScope
            }
        }

        var isBundled: Bool { ReadAlongBook.title(version) != nil }

        func accepts(_ manifest: Manifest) -> Bool {
            manifest.valid(revision: version, language: language, sentenceCounts: sentenceCounts)
        }
    }

    static func hasEdition(_ story: Story) -> Bool {
        sources(story).contains { manifest, folder in
            manifest.pages.allSatisfy { VerifiedAudioFile.matches(file($0, in: folder), digest: $0.sha256) }
        }
    }

    static func track(_ story: Story, page: Int) -> (URL, [Double])? {
        for (manifest, folder) in sources(story) where manifest.pages.indices.contains(page) {
            let entry = manifest.pages[page]
            let url = file(entry, in: folder)
            guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe), valid(bytes, for: entry) else { continue }
            return (url, entry.starts)
        }
        return nil
    }

    static func timings(_ story: Story) -> [Double]? {
        sources(story).first { manifest, folder in
            manifest.pages.allSatisfy { VerifiedAudioFile.matches(file($0, in: folder), digest: $0.sha256) }
        }?.0.pages.map(\.seconds)
    }

    static func duration(_ story: Story) -> Double? {
        timings(story)?.reduce(0, +)
    }

    static func removeDownload(_ story: Story) throws {
        guard !story.isBundled, let folder = cacheFolder(story) else { return }
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    static func removeGenerated(scope: String) {
        guard FamilyAudioCachePolicy.validDigest(scope) else { return }
        try? FileManager.default.removeItem(at: cacheRoot.appending(path: scope))
    }

    @MainActor
    static func download(_ story: Story, client: FamilyVoiceClient = .shared) async throws {
        guard client.connected, let folder = cacheFolder(story) else {
            throw VoiceFailure("请联网并由家长登录后重试。")
        }
        let generation = client.generation
        let endpoint = story.isBundled ? "device-narration" : "story-narration"
        let path = "/read-along/" + endpoint + "/" + story.version.uuidString.lowercased()
        let manifest = try await client.decode(Manifest.self, path + "/manifest")
        guard story.accepts(manifest) else { throw VoiceFailure("旁白版本和绘本内容不匹配。") }
        try await install(manifest, in: folder) { page in
            let bytes = try await client.approvedDevicePage(path + "/\(page.number)", release: manifest.releaseId)
            guard generation == client.generation else { throw CancellationError() }
            return bytes
        }
    }

    /// The active pointer changes only after the entire release is verified.
    @MainActor
    static func install(_ manifest: Manifest, in folder: URL,
                        fetch: (Manifest.Page) async throws -> Data) async throws {
        let partial = folder.appending(path: ".partial", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        let destination = folder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: destination) } }
        for page in manifest.pages {
            try Task.checkCancellation()
            let staged = file(page, in: partial)
            let bytes: Data
            if let existing = try? Data(contentsOf: staged), valid(existing, for: page) {
                bytes = existing
            } else {
                bytes = try await fetch(page)
                guard valid(bytes, for: page) else { throw VoiceFailure("旁白文件校验失败，请重新下载。") }
                try bytes.write(to: staged, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            try bytes.write(to: file(page, in: destination), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        try Task.checkCancellation()
        try JSONEncoder().encode(manifest).write(to: destination.appending(path: "manifest.json"), options: .atomic)
        let pointer = folder.appending(path: "current")
        let existing = (try? String(contentsOf: pointer, encoding: .utf8)).flatMap(UUID.init(uuidString:))
        try destination.lastPathComponent.write(to: pointer, atomically: true, encoding: .utf8)
        published = true
        try? FileManager.default.removeItem(at: partial)
        if let existing, existing.uuidString != destination.lastPathComponent {
            try? FileManager.default.removeItem(at: folder.appending(path: existing.uuidString))
        }
    }

    private static func cacheFolder(_ story: Story) -> URL? {
        let id = story.version.uuidString.lowercased()
        if story.isBundled { return cacheRoot.appending(path: id) }
        guard let scope = story.cacheScope, FamilyAudioCachePolicy.validDigest(scope) else { return nil }
        return cacheRoot.appending(path: scope).appending(path: id)
    }

    private static func sources(_ story: Story) -> [(Manifest, URL)] {
        guard let folder = cacheFolder(story) else { return [] }
        var candidates = [URL]()
        if let raw = try? String(contentsOf: folder.appending(path: "current"), encoding: .utf8),
           let active = UUID(uuidString: raw) { candidates.append(folder.appending(path: active.uuidString)) }
        if story.isBundled, let bundled = Bundle.main.resourceURL {
            candidates.append(bundled.appending(path: "ReadAlongMedia/Approved/" + story.version.uuidString.lowercased()))
        }
        return candidates.compactMap { location in
            guard let bytes = try? Data(contentsOf: location.appending(path: "manifest.json")), bytes.count <= 64 * 1024,
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: bytes), story.accepts(manifest) else { return nil }
            return (manifest, location)
        }
    }

    private static func file(_ page: Manifest.Page, in folder: URL) -> URL {
        folder.appending(path: "\(page.number).\(page.fileExtension)")
    }

    private static func valid(_ data: Data, for page: Manifest.Page) -> Bool {
        guard data.count <= maxPageBytes else { return false }
        if page.format == "aac" {
            guard data.count > 8, data.subdata(in: 4..<8) == Data("ftyp".utf8) else { return false }
        } else {
            guard let pcm = try? VoicePCM(prefix: data, maxDuration: 62), pcm.sampleRate == 24_000,
                  pcm.start + pcm.byteCount <= data.count,
                  abs(Double(pcm.byteCount) / Double(pcm.bytesPerSecond) - page.seconds) < 0.05 else { return false }
        }
        let checksum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return checksum == page.sha256
    }
}

#if DEBUG
/// Local audition tracks have their own index and never qualify as reviewed provider assets.
enum PreviewNarration {
    struct Clip: Decodable {
        let number: Int
        let seconds: Double
        let starts: [Double]
        let sha256: String

        var url: URL? { folder?.appending(path: "\(number).m4a") }

        func matches(_ text: String) -> Bool {
            number >= 0 && seconds.isFinite && seconds > 0 && seconds <= 62 &&
                starts.count == ReadAlongTimeline.sentences(text).count &&
                ReadAlongTimeline.sentence(at: 0, starts: starts) == 0 &&
                (starts.last ?? .infinity) < seconds && FamilyAudioCachePolicy.validDigest(sha256)
        }
    }

    private static let folder = Bundle.main.resourceURL?.appending(path: "StoryVoices")
    private static let index: [String: Clip] = {
        guard let url = folder?.appending(path: "index.json"),
              let data = try? Data(contentsOf: url),
              let clips = try? JSONDecoder().decode([String: Clip].self, from: data) else { return [:] }
        return clips.filter { key, clip in
            guard let divider = key.firstIndex(of: "|"), let file = clip.url else { return false }
            let text = String(key[key.index(after: divider)...])
            return clip.matches(text) && FileManager.default.fileExists(atPath: file.path)
        }
    }()

    static func edition(language: String, pages: [String]) -> [Clip]? {
        let result = pages.compactMap { index[language + "|" + $0] }
        return !pages.isEmpty && result.count == pages.count ? result : nil
    }
}
#endif

/// Never resolve human recordings by a matching phrase or a family voice identifier.
private struct RecordedStory {
    let reader: String
    let pages: [ReadAlongBook.Page]

    init?(version: UUID, language: String, text: [String]) {
        guard let item = ReadAlongBook.recordings.first(where: { $0.versionID == version }),
              let name = item.reader, !name.isEmpty, item.language == language,
              !item.pages.isEmpty, item.pages.map({ $0.text(language: language) }) == text else { return nil }
        reader = name
        pages = item.pages
    }

    var available: Bool {
        pages.allSatisfy { page in
            guard let duration = page.duration, duration.isFinite, duration > 0,
                  let last = page.starts.last, last < duration, page.starts.count == page.sentences.count,
                  ReadAlongTimeline.sentence(at: 0, starts: page.starts) == 0,
                  let digest = page.sha256, let url = ReadAlongBook.media(page.audio) else { return false }
            return VerifiedAudioFile.matches(url, digest: digest)
        }
    }

    func track(_ index: Int) -> (URL, [Double])? {
        guard pages.indices.contains(index), let url = ReadAlongBook.media(pages[index].audio),
              let digest = pages[index].sha256, VerifiedAudioFile.matches(url, digest: digest) else { return nil }
        return (url, pages[index].starts)
    }
}

/// Select an entire edition before playback. Missing pages must not silently change voices.
struct ListeningAudio {
    let approved: ReadAlongApprovedAudio.Story
    private let recording: RecordedStory?
    #if DEBUG
    private let preview: [PreviewNarration.Clip]?
    #endif

    init(approved: ReadAlongApprovedAudio.Story, pages: [String], usePreview: Bool) {
        self.approved = approved
        recording = !ProductScope.current.localPreview || usePreview
            ? RecordedStory(version: approved.version, language: approved.language, text: pages) : nil
        #if DEBUG
        preview = usePreview && recording == nil ? PreviewNarration.edition(language: approved.language, pages: pages) : nil
        #endif
    }

    var available: Bool {
        if let recording { return recording.available }
        #if DEBUG
        if ProductScope.current.localPreview { return preview != nil }
        #endif
        return ReadAlongApprovedAudio.hasEdition(approved)
    }

    var title: String {
        if let recording { return "真人朗读 · " + recording.reader }
        #if DEBUG
        if preview != nil { return approved.language == "zh-CN" ? "故事女声 · 中文试听版" : "故事女声 · 英文试听版" }
        #endif
        return ReadAlongApprovedAudio.title
    }

    var timings: [Double]? {
        if let recording { return recording.available ? recording.pages.compactMap(\.duration) : nil }
        #if DEBUG
        if ProductScope.current.localPreview { return preview?.map(\.seconds) }
        #endif
        return ReadAlongApprovedAudio.timings(approved)
    }

    func track(page: Int) -> (URL, [Double])? {
        if let recording { return recording.track(page) }
        #if DEBUG
        if ProductScope.current.localPreview {
            guard let preview, preview.indices.contains(page), let file = preview[page].url,
                  VerifiedAudioFile.matches(file, digest: preview[page].sha256) else { return nil }
            return (file, preview[page].starts)
        }
        #endif
        return ReadAlongApprovedAudio.track(approved, page: page)
    }
}
