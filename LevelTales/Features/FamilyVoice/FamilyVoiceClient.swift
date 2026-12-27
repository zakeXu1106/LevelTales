import Foundation
import Combine
import CryptoKit

enum FamilyServiceConfiguration {
    static var origin: URL? {
        guard !ProductScope.current.localPreview, let value = Bundle.main.object(forInfoDictionaryKey: "FamilyIdentityServiceURL") as? String,
              let parts = URLComponents(string: value), parts.scheme == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.fragment == nil, parts.query == nil, ["", "/"].contains(parts.path) else { return nil }
        var canonical = parts
        canonical.path = ""
        return canonical.url
    }
}

struct VoiceBook {
    let id: UUID
    let versionID: UUID
    let title: String
    let locale: String
    let ageMonths: Int
    let pages: [String]
    var isTemplate = false
    var preferredVoiceID: String? = nil
}

struct VoiceDeletionReceipt: Decodable {
    let requestId: String
    let status: String
    let requestedAt: Int?
    let deletedAt: Int?
    let providerConfirmed: Bool
    let providerConfirmedAt: Int?
    let auditId: String?
}

enum VoiceRelation: String, CaseIterable, Decodable, Identifiable {
    case father, mother, grandfather, grandmother, other
    var id: Self { self }
    var label: String {
        switch self {
        case .father: "爸爸"
        case .mother: "妈妈"
        case .grandfather: "爷爷"
        case .grandmother: "奶奶"
        case .other: "其他"
        }
    }
}

struct FamilyVoice: Decodable, Identifiable {
    var id: String { voiceId }
    let voiceId: String
    let voiceRevisionId: String
    let label: String
    let status: String
    let owned: Bool
    let mode: String?
    let consentId: String?
    let sourceAssetId: String?
    let retakesRemaining: Int?
    let retakesReserved: Int?
    let replacesVoiceId: String?
    let replacementTracks: Int?
    let replacementBooks: Int?
    let previewHeard: Bool?
    let jobId: String?
    let deletionJobId: String?
    let deletionReceipt: VoiceDeletionReceipt?
    let relation: VoiceRelation?
    let comparisonText: String?
    let originalAvailable: Bool?
}

struct CastGrant: Decodable, Identifiable {
    var id: String { grantId }
    let grantId: String
    let versionId: String
    let pageNo: Int
    let voiceRevisionId: String
    let label: String
    let status: String
    let title: String?
    let text: String?

    var statusLabel: String {
        switch status {
        case "approved": "本人已同意"
        case "revoked": "已撤回或拒绝"
        case "pending": "等待本人确认"
        default: "授权不可用"
        }
    }
}

private struct CastGrantList: Decodable { let items: [CastGrant] }

struct VoiceJob: Decodable {
    let jobId: String
    let kind: String
    let status: String
    let stage: String
    let completed: Int
    let total: Int
    let retryable: Bool
    let error: String?
    var finished: Bool { ["succeeded", "failed", "cancelled"].contains(status) }

    var description: String {
        switch status {
        case "succeeded": return kind == "deletion" ? "删除处理完成" : "生成完成"
        case "failed": return "处理失败" + (error.map { " · " + $0 } ?? "")
        case "cancelled": return "任务已取消"
        case "retry_wait": return "等待服务重试"
        case "queued":
            return stage == "awaiting_recording_review" ? "等待核验声音本人授权" : "已排队"
        default: return "正在处理（\(completed)/\(total)）"
        }
    }
}

// Only a successful online listing can exclude an edition. An empty offline
// cache says nothing about the voice owner's consent.
struct FamilyNarrationCatalog: Equatable {
    enum Availability { case check, download, making, unavailable }
    let ready: Set<String>
    let making: String?

    func availability(_ id: String) -> Availability {
        if ready.contains(id) { return .download }
        return id == making ? .making : .unavailable
    }
}

struct VoiceFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

// The token is valid only at the origin the adult entered.
private final class NoVoiceRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class FamilyVoiceClient: ObservableObject {
    static let shared = FamilyVoiceClient()

    @Published private(set) var connected = false
    @Published private(set) var catalogUser: String?
    var catalogSignedIn: Bool { catalogUser != nil || connected }
    var fullCatalogAccess: Bool { ProductScope.current.localPreview || catalogSignedIn }
    @Published private(set) var isParentSession = false
    @Published private(set) var canManageVoices = false
    @Published private(set) var voices: [FamilyVoice] = []
    @Published private(set) var generation = UUID()
    @Published private(set) var editionChange = UUID()
    private var origin: URL?
    private var bearer = ""
    @Published private(set) var libraryScope: String?
    private var scope = ""
    private let session: URLSession
    private let audioSession: URLSession
    private var cacheScope = ""
    var narrationCacheScope: String? { connected && !cacheScope.isEmpty ? cacheScope : nil }
    private let audioCache = FamilyAudioCache()
    private var cacheGeneration = UUID()
    private var validatedEditions: Set<String> = []
    @Published private var catalogs: [UUID: FamilyNarrationCatalog] = [:]

    func availability(_ id: String, for version: UUID) -> FamilyNarrationCatalog.Availability {
        catalogs[version]?.availability(id) ?? .check
    }

    func isMakingNarration(for version: UUID) -> Bool { catalogs[version]?.making != nil }

    private func updateCatalog(_ catalog: FamilyNarrationCatalog?, for version: UUID) {
        if catalogs[version] != catalog { catalogs[version] = catalog }
    }

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: NoVoiceRedirects(), delegateQueue: nil)
        configuration.timeoutIntervalForResource = 180
        audioSession = URLSession(configuration: configuration, delegate: NoVoiceRedirects(), delegateQueue: nil)
        // Never restore, validate or erase an actual session while using the preview library.
        guard !ProductScope.current.localPreview else { return }
        catalogUser = FamilyAudioSessionKeychain.catalogUser
        if let saved = FamilyAudioSessionKeychain.load(),
           saved.address == FamilyServiceConfiguration.origin,
           FamilyAudioCachePolicy.validDigest(saved.scope) {
            origin = saved.address
            bearer = saved.token
            cacheScope = saved.scope
            connected = true
            let attempt = generation
            Task { [weak self] in await self?.restore(attempt) }
        } else {
            FamilyAudioSessionKeychain.clear()
        }
    }

    var address: String { origin?.absoluteString ?? "" }

    var activeVoices: [FamilyVoice] { voices.filter { $0.status == "active" } }

    func disconnect() {
        generation = UUID()
        FamilyAudioSessionKeychain.clear()
        invalidateCachedAudio()
        ReadAlongApprovedAudio.removeGenerated(scope: cacheScope)
        cacheScope = ""
        connected = false
        isParentSession = false
        canManageVoices = false
        voices = []
        bearer = ""
        origin = nil
        scope = ""
        libraryScope = nil
    }

    func rememberCatalogUser(_ user: String) throws {
        guard !user.isEmpty, FamilyAudioSessionKeychain.saveCatalogUser(user) else {
            throw VoiceFailure("无法在本机保存 Apple 登录，请重试。")
        }
        if catalogUser != nil && catalogUser != user { disconnect() }
        catalogUser = user
    }

    func signOut() {
        FamilyAudioSessionKeychain.clearCatalogUser()
        catalogUser = nil
        disconnect()
    }

    func connect(token: String) async throws {
        guard let url = FamilyServiceConfiguration.origin else { throw VoiceFailure("家庭云功能暂不可用。") }
        guard !token.isEmpty, token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw VoiceFailure("家庭身份未能确认，请重新登录。")
        }
        disconnect()
        let attempt = generation
        origin = url
        bearer = token
        do {
            try await establishSession(at: url)
            try await refresh()
            connected = true
            FamilyAudioSessionKeychain(address: url, token: token, scope: cacheScope).save()
        } catch {
            if generation == attempt { disconnect() }
            throw error
        }
    }

    private func restore(_ attempt: UUID) async {
        guard let origin else { return }
        do {
            try await establishSession(at: origin, expectedCacheScope: cacheScope)
            try await refresh()
        } catch is CancellationError {
        } catch {
            if generation == attempt && !Self.transportUnavailable(error) { disconnect() }
        }
    }

    private func establishSession(at url: URL, expectedCacheScope: String? = nil) async throws {
        let me = try await object("/session")
        guard let family = me["familyId"] as? String, let member = me["memberId"] as? String,
              !family.isEmpty, !member.isEmpty else { throw VoiceFailure("服务未能确认家庭身份。") }
        let familyScope = Self.digest(url.absoluteString + "|" + family)
        let memberScope = Self.digest(familyScope + "|" + member)
        guard expectedCacheScope == nil || expectedCacheScope == memberScope else {
            throw VoiceFailure("服务未能确认本机保存的家庭身份。")
        }
        scope = familyScope
        cacheScope = memberScope
        libraryScope = scope
        let role = me["role"] as? String
        let adult = me["adult"] as? Bool == true
        isParentSession = role == "parent" && adult
        canManageVoices = adult && (role == "parent" || role == "adult")
    }

    private static func digest(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func transportUnavailable(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
             .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
            return true
        default:
            return false
        }
    }

    func refresh() async throws {
        guard canManageVoices else { voices = []; return }
        struct ListResponse: Decodable { let voices: [FamilyVoice] }
        voices = try await decode(ListResponse.self, "/voices").voices
    }

    private func data(_ path: String, method: String, body: [String: Any]?, range: String? = nil,
                      key: String? = nil, ifMatch: String? = nil, query: [URLQueryItem] = [],
                      completeAudio: Bool = false) async throws -> (Data, HTTPURLResponse) {
        guard let origin, path.hasPrefix("/"), !path.contains(".."),
              !path.contains("?"), !path.contains("#") else { throw VoiceFailure("请先连接本人家庭会话。") }
        let start = generation
        let url = origin.appendingPathComponent("v1").appendingPathComponent(String(path.dropFirst()))
            .appending(queryItems: query)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let ifMatch { request.setValue(ifMatch, forHTTPHeaderField: "If-Match") }
        if let key { request.setValue(key, forHTTPHeaderField: "Idempotency-Key") }
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        let transport = completeAudio ? audioSession : session
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            // Cancelling a view's task can surface as URLError.cancelled. A
            // cancelled check must neither evict a lease nor grant offline access.
            if Task.isCancelled || start != generation || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw error
        }
        try Task.checkCancellation()
        guard start == generation else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw VoiceFailure("家庭服务未响应。") }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { disconnect(); throw VoiceFailure("会话已过期，请重新连接。") }
            let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let code = info?["code"] as? String ?? ""
            let explanations = [
                "adult_verification_required": "请先由服务核验授权人本人的成年身份。",
                "read_along_story_limit": "暂无可用绘本名额。每个家庭第一本完整免费，可先完成或放弃已占名额的绘本，也可在「购买与恢复」解锁更多。",
                "read_along_voice_limit": "已达到家庭音色额度。请在家长空间升级，或由声音本人撤回旧授权。",
                "read_along_bundled_voice_paid": "可免费为《龟兔赛跑》制作一次家庭版，其他内置书需买断。",
                "trial_narration_used": "这项免费配音已使用或正在制作，可重下已有音轨。",
                "retake_limit": "同一人的两次免费重录已用完，原声音仍可用。",
                "story_review_changed": "作品已有更新，请重新打开并审核最新内容。",
                "story_choose_art": "请先确认保留原图还是替换为新图。",
                "storekit_verifier_unconfigured": "家庭服务还未配置购买验证。请稍后恢复购买。",
                "storekit_different_family": "这笔购买已关联另一组家庭账号。",
                "invalid_storekit_receipt": "家庭服务无法验证这笔购买。",
                "challenge_inactive": "挑战已过期，请重新获取挑战并录制。",
                "original_preview_required": "请先试听本次录制的原声。",
                "outline_limit": "近期建立的大纲已达上限，请稍后再试。",
                "story_segment_changed": "这一段已经改过，请重新选择段落。",
                "voice_retake_pending": "这个声音已有一份待审核重录。请先试听或撤回待审核的音色。",
                "voice_provider_mode_changed": "声音服务配置已更新，请重新获取挑战并确认授权。",
                "invalid_wav": "请选择 16 位 PCM 单声道 WAV 音频。",
                "sample_duration": "样本需 10–60 秒有效语音，授权录音至少 1 秒。",
                "sample_clipped": "声音严重失真，请稍微远离麦克风重新录制。",
                "sample_silent": "没有检测到足够清晰的声音，请检查麦克风。",
                "sample_noise": "背景噪声较大，请换到安静的房间。",
                "read_along_audio_redo_paid": "重读或换音色需要买断解锁。",
                "story_segment_limit": "已达到本书的音频重做次数上限。",
                "device_narration_unavailable": "服务暂未提供这本书已审核的旁白，请稍后重试。",
                "edition_invalidated": "此版本的旁白已停用。",
                "consent_inactive": "声音授权已失效。",
                "voice_inactive": "这个家庭声音当前已停用。",
                "cast_grant_required": "角色授权未齐全或已撤回，请重新查询。",
                "content_safety_rejected": "内容未通过安全检查，请修改绘本。",
                "version_conflict": "服务器已有更新版本，请重新核对文字。"
            ]
            throw VoiceFailure(explanations[code] ?? "服务无法完成此操作（\(code.isEmpty ? String(http.statusCode) : code)）。")
        }
        return (data, http)
    }

    func object(_ path: String, _ method: String = "GET", _ body: [String: Any]? = nil, key: String? = nil, ifMatch: String? = nil) async throws -> [String: Any] {
        let (bytes, _) = try await data(path, method: method, body: body, key: key, ifMatch: ifMatch)
        if path.hasPrefix("/voice-consents/") && path.hasSuffix("/revoke") {
            invalidateVoice(voices.first { voice in
                guard let consent = voice.consentId else { return false }
                return path == "/voice-consents/" + consent + "/revoke"
            }?.voiceId)
        } else if path.hasPrefix("/voices/") && (method == "DELETE" || path.hasSuffix("/deactivate") || path.hasSuffix("/activate")) {
            let id = String(path.split(separator: "/")[1])
            if path.hasSuffix("/activate") {
                // The previous model is invalidated only on a successful replacement.
                invalidateVoice(voices.first(where: { $0.voiceId == id })?.replacesVoiceId)
            } else {
                invalidateVoice(id)
            }
        } else if path.hasPrefix("/cast-grants/") && path.hasSuffix("/revoke") {
            invalidateCachedAudio()
        }
        if bytes.isEmpty { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw VoiceFailure("家庭服务响应格式有误。")
        }
        return object
    }

    func decode<T: Decodable>(_ type: T.Type, _ path: String, query: [URLQueryItem] = []) async throws -> T {
        let (bytes, _) = try await data(path, method: "GET", body: nil, query: query)
        return try JSONDecoder().decode(type, from: bytes)
    }

    func preview(_ voice: FamilyVoice) async throws -> Data {
        _ = try await object("/voices/\(voice.id)/preview", "POST", [:])
        return try await data("/voices/\(voice.id)/preview", method: "GET", body: nil).0
    }

    func storySegmentAudio(_ id: String) async throws -> Data {
        try await data("/read-along/segments/\(id)/listen", method: "GET", body: nil).0
    }

    func originalPreview(_ voice: FamilyVoice) async throws -> Data {
        try await data("/voices/\(voice.id)/original", method: "GET", body: nil).0
    }

    func segment(_ path: String, from: Int, to: Int) async throws -> Data {
        let (bytes, http) = try await data(path, method: "GET", body: nil, range: "bytes=\(from)-\(to)")
        guard http.statusCode == 206,
              http.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(from)-") == true,
              !bytes.isEmpty, bytes.count <= to - from + 1 else {
            throw VoiceFailure("家庭服务未提供受保护的分段音频。")
        }
        return bytes
    }

    func goodnight(edition: String, page: Int) async throws -> Data {
        guard validatedEditions.contains(edition) else { throw VoiceFailure("家庭旁白需要重新验证。") }
        let attempt = cacheGeneration
        do {
            let path = "/editions/\(edition)/goodnight/\(page)"
            let (bytes, response) = try await data(path, method: "GET", body: nil)
            guard attempt == cacheGeneration, validatedEditions.contains(edition) else { throw CancellationError() }
            guard response.mimeType == "audio/wav", bytes.count <= 960_000,
                  (try? VoicePCM(prefix: bytes)) != nil else {
                throw VoiceFailure("暂时不能播放晚安语音。")
            }
            try? audioCache.storeGoodnight(bytes, edition: edition, page: page, scope: cacheScope)
            return bytes
        } catch where Self.transportUnavailable(error) {
            guard attempt == cacheGeneration, validatedEditions.contains(edition),
                  let clip = audioCache.goodnight(edition: edition, page: page, scope: cacheScope) else { throw error }
            return clip
        }
    }

    func approvedDevicePage(_ path: String, release: String) async throws -> Data {
        let (bytes, response) = try await data(path, method: "GET", body: nil,
            query: [URLQueryItem(name: "release", value: release)], completeAudio: true)
        guard response.mimeType == "audio/wav", bytes.count <= 3 * 1024 * 1024 else {
            throw VoiceFailure("旁白文件暂时不可用。")
        }
        return bytes
    }

    func job(_ id: String) async throws -> VoiceJob { try await decode(VoiceJob.self, "/jobs/\(id)") }

    // The member digest is available from Keychain before the first network
    // request. Import old family-scoped references only after session verification.
    private func referenceKey(_ book: UUID, _ version: UUID, pending: Bool = false) -> String {
        Self.referenceKey(book, version, pending: pending, member: cacheScope, family: scope)
    }

    static func referenceKey(_ book: UUID, _ version: UUID, pending: Bool, member: String,
                             family: String, defaults: UserDefaults = .standard) -> String {
        let suffix = "|" + book.uuidString + "|" + version.uuidString + (pending ? "|pending" : "")
        let key = "xiaoya.family.edition|" + member + suffix
        if !family.isEmpty && !member.isEmpty && member != family {
            let oldKey = "xiaoya.family.edition|" + family + suffix
            if let value = defaults.object(forKey: oldKey) {
                if defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
                defaults.removeObject(forKey: oldKey)
            }
        }
        return key
    }

    func edition(_ book: UUID, _ version: UUID) -> String? {
        guard connected else { return nil }
        return UserDefaults.standard.string(forKey: referenceKey(book, version))
    }

    struct Narration: Decodable, Identifiable {
        let editionId: String
        let label: String
        let mode: String?
        let voiceIds: [String]?
        let createdAt: Int?
        var id: String { editionId }
        var isFixture: Bool { mode == "fixture" }
    }

    struct ListeningVoice: Decodable, Identifiable {
        let voiceId: String
        let relation: VoiceRelation
        var id: String { voiceId }
        var title: String { relation == .other ? "家人" : relation.label }
    }

    func listeningVoices() async throws -> [ListeningVoice] {
        struct Response: Decodable { let items: [ListeningVoice] }
        if scope.isEmpty, let origin { try await establishSession(at: origin, expectedCacheScope: cacheScope) }
        return try await decode(Response.self, "/read-along/voices").items
    }

    func offlineNarration(_ edition: String, book: VoiceBook) -> (label: String, expiry: Date)? {
        guard let scope = narrationCacheScope,
              let record = audioCache.completeRecord(edition: edition, book: book, scope: scope)
        else { return nil }
        return (record.mode == "fixture" ? "测试音效" : record.label, record.validUntil)
    }

    func narrations(for book: VoiceBook) async throws -> [Narration] {
        guard connected else { return [] }
        let attempt = cacheGeneration
        let records = audioCache.records(for: book, scope: cacheScope)
        do {
            // On cold launch, confirm the current account before discovering online assets.
            if scope.isEmpty, let origin { try await establishSession(at: origin, expectedCacheScope: cacheScope) }
            guard attempt == cacheGeneration else { throw CancellationError() }
            guard let version = remoteVersion(for: book) else {
                updateCatalog(nil, for: book.versionID)
                removeCachedEditions(records)
                return []
            }
            struct Editions: Decodable { let items: [Narration]; let mode: String? }
            let response = try await decode(Editions.self, "/versions/" + version + "/editions")
            let result = response.items.map {
                Narration(editionId: $0.editionId, label: $0.label, mode: $0.mode ?? response.mode, voiceIds: $0.voiceIds, createdAt: $0.createdAt)
            }
            let allowed = Set(result.map(\.editionId))
            guard attempt == cacheGeneration else { throw CancellationError() }
            removeCachedEditions(records.filter { !allowed.contains($0.edition) })
            var making: String?
            if let ids = pending(for: book), let id = ids["edition"] {
                if allowed.contains(id) {
                    setPending(nil, book: book)
                    if edition(book.id, book.versionID) == nil { remember(edition: id, book: book) }
                } else if let task = ids["job"], let status = try? await job(task), !status.finished,
                          pending(for: book) == ids {
                    making = id
                }
            }
            try Task.checkCancellation()
            guard attempt == cacheGeneration else { throw CancellationError() }
            updateCatalog(.init(ready: allowed, making: making), for: book.versionID)
            return result
        } catch where Self.transportUnavailable(error) {
            guard attempt == cacheGeneration else { throw CancellationError() }
            updateCatalog(nil, for: book.versionID)
            return audioCache.records(for: book, scope: cacheScope).map {
                Narration(editionId: $0.edition, label: $0.label, mode: $0.mode, voiceIds: $0.voiceIds, createdAt: $0.createdAt)
            }
        } catch {
            if !(error is CancellationError), attempt == cacheGeneration {
                updateCatalog(nil, for: book.versionID)
                removeCachedEditions(records)
            }
            throw error
        }
    }

    /// Rechecks authorization before every listening session. A complete verified copy can
    /// cover transport loss, but an HTTP/authentication failure can never grant offline access.
    func prepareCachedEdition(_ narration: Narration, for book: VoiceBook) async throws {
        let edition = narration.editionId
        let state = availability(edition, for: book.versionID)
        guard state != .unavailable, state != .making, connected,
              FamilyAudioCachePolicy.validIdentifier(edition) else {
            throw VoiceFailure("此家庭有声版暂时不可用。")
        }
        guard !book.pages.isEmpty else { throw VoiceFailure("此绘本没有可播放页面。") }
        let requestScope = cacheScope
        let attempt = cacheGeneration
        let path = "/editions/" + edition
        let checkedAt = Date.now
        validatedEditions.remove(edition)
        do {
            if scope.isEmpty, let origin { try await establishSession(at: origin, expectedCacheScope: cacheScope) }
            let manifest = try await decode(FamilyAudioManifest.self, path + "/manifest")
            guard manifest.editionId == edition, manifest.versionId == remoteVersion(for: book),
                  manifest.pages.map(\.pageNo).sorted() == Array(1...book.pages.count) else {
                throw VoiceFailure("此有声版和本机绘本的版本不一致。")
            }
            guard attempt == cacheGeneration, requestScope == cacheScope else { throw CancellationError() }
            guard let offline = manifest.offline else {
                removeCachedEdition(edition)
                return  // Continue over the protected streaming route for older server deployments.
            }
            guard offline.downloadUrl == "/v1" + path + "/download",
                  (44...FamilyAudioCachePolicy.maxBytes).contains(offline.bytes),
                  FamilyAudioCachePolicy.validDigest(offline.sha256),
                  let until = FamilyAudioCachePolicy.leaseEnd(serverEnd: offline.until, now: checkedAt) else {
                throw VoiceFailure("此家庭有声版的离线校验信息不完整。")
            }
            let starts = manifest.pages.sorted { $0.pageNo < $1.pageNo }.map { $0.sentenceStarts ?? [] }
            let existing = try audioCache.renew(edition: edition, book: book, scope: requestScope,
                                                 label: narration.label, mode: narration.mode, digest: offline.sha256,
                                                 pageCount: book.pages.count, checkedAt: checkedAt, validUntil: until, sentenceStarts: starts, voiceIds: narration.voiceIds, createdAt: narration.createdAt)
            if !existing {
                removeCachedEdition(edition)
                let (bytes, response) = try await data(path + "/download", method: "GET", body: nil, completeAudio: true)
                guard attempt == cacheGeneration, requestScope == cacheScope else { throw CancellationError() }
                guard response.statusCode == 200 else { throw VoiceFailure("家庭服务未提供完整的有声绘本。") }
                try audioCache.store(bytes, manifest: offline, edition: edition, book: book,
                                     scope: requestScope, label: narration.label, mode: narration.mode,
                                     checkedAt: checkedAt, validUntil: until, sentenceStarts: starts, voiceIds: narration.voiceIds, createdAt: narration.createdAt)
            }
            try Task.checkCancellation()
            guard attempt == cacheGeneration, requestScope == cacheScope else { throw CancellationError() }
            validatedEditions.insert(edition)
        } catch where Self.transportUnavailable(error) {
            guard attempt == cacheGeneration, requestScope == cacheScope,
                  audioCache.completeRecord(edition: edition, book: book, scope: requestScope) != nil else {
                throw error
            }
            validatedEditions.insert(edition)
        } catch {
            if !(error is CancellationError), attempt == cacheGeneration, requestScope == cacheScope {
                removeCachedEdition(edition)
            }
            throw error
        }
    }

    func cachedPage(edition: String, page: Int) -> URL? {
        guard connected, validatedEditions.contains(edition) else { return nil }
        return audioCache.page(edition: edition, page: page, scope: cacheScope)
    }

    func cachedSentenceStarts(edition: String, page: Int) -> [Double] {
        guard connected, validatedEditions.contains(edition) else { return [] }
        return audioCache.timing(edition: edition, page: page, scope: cacheScope)
    }

    private func invalidateVoice(_ voice: String?) {
        guard let voice, let scope = narrationCacheScope else { invalidateCachedAudio(); return }
        cacheGeneration = UUID()
        catalogs.removeAll()
        for id in audioCache.affectedEditions(voice: voice, scope: scope) { removeCachedEdition(id) }
        editionChange = UUID()
    }

    func invalidateCachedAudio() {
        cacheGeneration = UUID()
        catalogs.removeAll()
        validatedEditions.removeAll()
        audioCache.removeAll()
        editionChange = UUID()
    }

    func bindReadAlongVersion(book: UUID, version: UUID, contentHash: String) {
        guard connected, !scope.isEmpty else { return }
        let local = version.uuidString.lowercased()
        let key = "xiaoya.family.book|" + scope + "|" + book.uuidString
        UserDefaults.standard.set(["bookId": book.uuidString.lowercased(), "versionId": local,
                                   "localRevision": local, "contentHash": contentHash], forKey: key)
    }

    private func remoteVersion(for book: VoiceBook) -> String? {
        if book.isTemplate { return book.versionID.uuidString.lowercased() }
        let local = book.versionID.uuidString.lowercased()
        let key = "xiaoya.family.book|" + scope + "|" + book.id.uuidString
        guard let saved = UserDefaults.standard.dictionary(forKey: key) as? [String: String],
              saved["localRevision"] == local, let remote = saved["versionId"],
              FamilyAudioCachePolicy.validIdentifier(remote) else { return nil }
        return remote
    }

    func removeDownloadedNarrations(for book: VoiceBook) {
        guard let scope = narrationCacheScope else { return }
        removeCachedEditions(audioCache.records(for: book, scope: scope))
    }

    private func removeCachedEditions(_ records: [FamilyAudioCache.Record]) {
        for record in records { removeCachedEdition(record.edition) }
    }

    private func removeCachedEdition(_ id: String) {
        audioCache.remove(edition: id, scope: cacheScope)
        validatedEditions.remove(id)
    }

    func approvedVersion(for book: VoiceBook) async throws -> String {
        let language = book.locale.hasPrefix("en") ? "en" : "zh-Hans"
        let ageBand: String
        switch book.ageMonths {
        case 0..<24: ageBand = "0-23"
        case 24..<48: ageBand = "24-47"
        case 48..<72: ageBand = "48-71"
        default: ageBand = "72+"
        }
        let local = book.versionID.uuidString.lowercased()
        let bookKey = "xiaoya.family.book|" + scope + "|" + book.id.uuidString
        let saved = UserDefaults.standard.dictionary(forKey: bookKey) as? [String: String]
        var response: [String: Any]
        if book.isTemplate {
            let path = "/books/" + book.id.uuidString.lowercased() + "/versions/" + local
            response = try await object(path)
        } else if let saved, saved["localRevision"] == local {
            response = saved
        } else {
            var body: [String: Any] = ["title": book.title, "language": language, "ageBand": ageBand,
                                       "pages": book.pages.map { ["text": $0] }]
            if let id = saved?["bookId"], let previous = saved?["contentHash"] {
                response = try await object("/books/" + id + "/versions", "POST", body,
                                            key: "revision-" + local, ifMatch: previous)
            } else {
                body["localBookId"] = book.id.uuidString.lowercased()
                response = try await object("/books", "POST", body, key: "book-" + local)
            }
        }
        let id = try voiceField("versionId", in: response)
        let hash = try voiceField("contentHash", in: response)
        if book.isTemplate {
            let remoteText = (response["pages"] as? [[String: Any]])?.compactMap { $0["text"] as? String }
            guard remoteText == book.pages, response["title"] as? String == book.title else {
                throw VoiceFailure("当前目录版本与本机文字不一致，请重新打开经审核的版本。")
            }
        } else {
            let remoteBook = try voiceField("bookId", in: response)
            UserDefaults.standard.set(["bookId": remoteBook, "versionId": id, "contentHash": hash,
                                       "localRevision": local], forKey: bookKey)
        }
        _ = try await object("/versions/" + id + "/approvals", "POST",
                             ["contentHash": hash, "decision": "approved"], key: "approve-" + local)
        return id
    }

    func requestCastGrants(version: String, narrator: String, overrides: [String: String]) async throws -> [CastGrant] {
        let (bytes, _) = try await data("/versions/" + version + "/cast-grants", method: "POST", body: [
            "voiceRevisionId": narrator,
            "pageVoiceRevisionIds": overrides,
        ])
        return try JSONDecoder().decode(CastGrantList.self, from: bytes).items
    }

    func myCastGrants() async throws -> [CastGrant] {
        try await decode(CastGrantList.self, "/cast-grants").items
    }

    func respondToCastGrant(_ grant: CastGrant, approve: Bool) async throws {
        let action = approve ? "approve" : "revoke"
        _ = try await object("/cast-grants/" + grant.id + "/" + action, "POST", [:])
    }

    func pending(for book: VoiceBook) -> [String: String]? {
        guard connected else { return nil }
        return UserDefaults.standard.dictionary(forKey: referenceKey(book.id, book.versionID, pending: true)) as? [String: String]
    }

    func setPending(_ ids: [String: String]?, book: VoiceBook) {
        guard connected else { return }
        let key = referenceKey(book.id, book.versionID, pending: true)
        if let ids { UserDefaults.standard.set(ids, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
        updateCatalog(nil, for: book.versionID)
    }

    func remember(edition: String, book: VoiceBook) {
        guard connected else { return }
        updateCatalog(nil, for: book.versionID)
        UserDefaults.standard.set(edition, forKey: referenceKey(book.id, book.versionID))
        editionChange = UUID()
    }
}

func voiceField(_ key: String, in object: [String: Any]) throws -> String {
    guard let result = object[key] as? String, !result.isEmpty,
          result.count <= 128, result.allSatisfy({ $0.isLetter || $0.isNumber || "-_".contains($0) }) else {
        throw VoiceFailure("家庭服务缺少有效标识。")
    }
    return result
}

#if DEBUG
import Security

private final class PairedMac: NSObject, URLSessionTaskDelegate {
    let fingerprint: String
    init(_ fingerprint: String) { self.fingerprint = fingerprint }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let leaf = SecTrustGetCertificateAtIndex(trust, 0),
              SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
                .map({ String(format: "%02x", $0) }).joined() == fingerprint else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
#endif

extension FamilyVoiceClient {
    func personalSpeech(_ text: String, pin: String, version: String) async throws -> Data {
        let body: [String: Any] = ["text": text, "version": version, "consent": true]
        let reply: [String: Any]
        #if DEBUG
        if !pin.isEmpty {
            let fields = pin.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|")
            guard fields.count == 3, fields[1].count == 64, fields[2].count == 32,
                  fields[1].allSatisfy({ $0.isHexDigit }), fields[2].allSatisfy({ $0.isHexDigit }) else {
                throw VoiceFailure("请从 Mac 复制完整配对码")
            }
            let octets = fields[0].components(separatedBy: ".").compactMap { UInt8($0) }
            guard octets.count == 4, octets.map({ String($0) }).joined(separator: ".") == fields[0],
                  octets[0] == 10 || (octets[0] == 192 && octets[1] == 168)
                    || (octets[0] == 172 && (16...31).contains(octets[1])) || fields[0] == "127.0.0.1",
                  let url = URL(string: "https://\(fields[0]):18763/voice") else {
                throw VoiceFailure("请检查 Mac 局域网地址")
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("Bearer " + fields[2], forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let session = URLSession(configuration: .ephemeral, delegate: PairedMac(fields[1]), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (bytes, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw VoiceFailure("请检查 Mac 配对码与百炼额度") }
            reply = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] ?? [:]
        } else {
            reply = try await object("/personal-speech", "POST", body)
        }
        #else
        reply = try await object("/personal-speech", "POST", body)
        #endif
        guard reply["version"] as? String == version,
              let encoded = reply["audio"] as? String, let audio = Data(base64Encoded: encoded),
              audio.count < 2_000_000 else { throw VoiceFailure("未能生成旁白") }
        return audio
    }
}
