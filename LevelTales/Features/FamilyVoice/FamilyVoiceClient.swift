import Foundation
import Combine
import CryptoKit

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

struct FamilyVoice: Decodable, Identifiable {
    var id: String { voiceId }
    let voiceId: String
    let voiceRevisionId: String
    let label: String
    let status: String
    let owned: Bool
    let consentId: String?
    let sourceAssetId: String?
    let previewHeard: Bool?
    let jobId: String?
    let deletionJobId: String?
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
        case "queued": return "已排队"
        default: return "正在处理（\(completed)/\(total)）"
        }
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

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: NoVoiceRedirects(), delegateQueue: nil)
    }

    var address: String { origin?.absoluteString ?? "" }

    var activeVoices: [FamilyVoice] { voices.filter { $0.status == "active" } }

    func disconnect() {
        generation = UUID()
        connected = false
        isParentSession = false
        canManageVoices = false
        voices = []
        bearer = ""
        origin = nil
        scope = ""
        libraryScope = nil
    }

    func connect(address: String, token: String) async throws {
        disconnect()
        guard let components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, ["", "/"].contains(components.path),
              let url = components.url else { throw VoiceFailure("请输入私有服务的完整地址。") }
        var secure = components.scheme == "https"
        #if DEBUG
        secure = secure || (components.scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host))
        #endif
        guard secure else { throw VoiceFailure("请使用 HTTPS。调试版模拟器也支持本机回环 HTTP。") }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw VoiceFailure("请输入由私有服务发放的本人会话令牌。")
        }
        let attempt = generation
        origin = url
        bearer = token
        do {
            let me = try await object("/session")
            guard let family = me["familyId"] as? String, let member = me["memberId"] as? String,
                  !family.isEmpty, !member.isEmpty else { throw VoiceFailure("服务未能确认家庭身份。") }
            scope = SHA256.hash(data: Data((url.absoluteString + "|" + family).utf8))
                .map { String(format: "%02x", $0) }.joined()
            libraryScope = scope
            let role = me["role"] as? String
            let adult = me["adult"] as? Bool == true
            isParentSession = role == "parent" && adult
            canManageVoices = adult && (role == "parent" || role == "adult")
            try await refresh()
            connected = true
        } catch {
            if generation == attempt { disconnect() }
            throw error
        }
    }

    func refresh() async throws {
        guard canManageVoices else { voices = []; return }
        struct ListResponse: Decodable { let voices: [FamilyVoice] }
        voices = try await decode(ListResponse.self, "/voices").voices
    }

    private func data(_ path: String, method: String, body: [String: Any]?, range: String? = nil, key: String? = nil, ifMatch: String? = nil, query: [URLQueryItem] = []) async throws -> (Data, HTTPURLResponse) {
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
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard start == generation else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw VoiceFailure("家庭服务未响应。") }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { disconnect(); throw VoiceFailure("会话已过期，请重新连接。") }
            let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let code = info?["code"] as? String ?? ""
            let explanations = [
                "adult_verification_required": "请先由服务核验授权人本人的成年身份。",
                "challenge_inactive": "挑战已过期，请重新获取挑战并录制。",
                "invalid_wav": "请选择 16 位 PCM 单声道 WAV 音频。",
                "sample_duration": "样本需 10–60 秒有效语音，授权录音至少 1 秒。",
                "sample_clipped": "声音严重失真，请稍微远离麦克风重新录制。",
                "sample_silent": "没有检测到足够清晰的声音，请检查麦克风。",
                "sample_noise": "背景噪声较大，请换到安静的房间。",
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

    func segment(_ path: String, from: Int, to: Int) async throws -> Data {
        let (bytes, http) = try await data(path, method: "GET", body: nil, range: "bytes=\(from)-\(to)")
        guard http.statusCode == 206,
              http.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(from)-") == true,
              !bytes.isEmpty, bytes.count <= to - from + 1 else {
            throw VoiceFailure("家庭服务未提供受保护的分段音频。")
        }
        return bytes
    }

    func job(_ id: String) async throws -> VoiceJob { try await decode(VoiceJob.self, "/jobs/\(id)") }

    private func referenceKey(_ book: UUID, _ version: UUID) -> String {
        "xiaoya.family.edition|" + scope + "|" + book.uuidString + "|" + version.uuidString
    }

    func edition(_ book: UUID, _ version: UUID) -> String? {
        guard connected else { return nil }
        return UserDefaults.standard.string(forKey: referenceKey(book, version))
    }

    struct Narration: Decodable, Identifiable {
        let editionId: String
        let label: String
        var id: String { editionId }
    }

    func narrations(for book: VoiceBook) async throws -> [Narration] {
        guard connected else { return [] }
        let version: String
        if book.isTemplate {
            version = book.versionID.uuidString.lowercased()
        } else {
            let key = "xiaoya.family.book|" + scope + "|" + book.id.uuidString
            guard let saved = UserDefaults.standard.dictionary(forKey: key) as? [String: String],
                  saved["localRevision"] == book.versionID.uuidString.lowercased(),
                  let remote = saved["versionId"] else { return [] }
            version = remote
        }
        struct Editions: Decodable { let items: [Narration] }
        return try await decode(Editions.self, "/versions/" + version + "/editions").items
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
        if !approve { editionChange = UUID() }
    }

    func pending(for book: VoiceBook) -> [String: String]? {
        guard connected else { return nil }
        return UserDefaults.standard.dictionary(forKey: referenceKey(book.id, book.versionID) + "|pending") as? [String: String]
    }

    func setPending(_ ids: [String: String]?, book: VoiceBook) {
        guard connected else { return }
        let key = referenceKey(book.id, book.versionID) + "|pending"
        if let ids { UserDefaults.standard.set(ids, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }

    func remember(edition: String, book: VoiceBook) {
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
