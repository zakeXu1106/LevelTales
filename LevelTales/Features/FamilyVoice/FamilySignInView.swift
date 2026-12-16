import AuthenticationServices
import CryptoKit
import Foundation
import SwiftUI

private final class IdentityRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
private enum AppleFamilyIdentity {
    static var origin: URL? { FamilyServiceConfiguration.origin }

    static func post(to url: URL, endpoint: String = "sessions", path: String, body: [String: Any]) async throws -> [String: Any] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 20
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: IdentityRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url.appendingPathComponent("v1").appendingPathComponent(endpoint).appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw VoiceFailure("家庭身份服务未能确认本次请求。请稍后重试。")
        }
        guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VoiceFailure("家庭身份服务返回了无法读取的结果。")
        }
        return payload
    }
}

@MainActor
enum AccountDeletionLocalCleanup {
    static let key = "xiaoya.accountDeletionPendingLocalWipe"
    static let requestKey = "xiaoya.accountDeletionUnconfirmedRequest"
    static var requestInFlight = false

    static var isPending: Bool { UserDefaults.standard.bool(forKey: key) }
    static var hasUnconfirmedRequest: Bool { UserDefaults.standard.string(forKey: requestKey) != nil }

    static func requestBody(_ requestID: String) -> [String: Any] {
        ["confirm": true, "requestId": requestID]
    }

    static func retainRequest(_ requestID: String, origin: String) {
        UserDefaults.standard.set(origin + "\n" + requestID, forKey: requestKey)
    }

    static func recoverReceipt() async throws -> Bool {
        guard let retained = UserDefaults.standard.string(forKey: requestKey) else { return false }
        let components = retained.split(separator: "\n")
        guard components.count == 2, UUID(uuidString: String(components[1])) != nil,
              let parts = URLComponents(string: String(components[0])), let origin = parts.url,
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path) else {
            throw VoiceFailure("无法读取待确认的账号删除请求。")
        }
        var secure = parts.scheme == "https"
        #if DEBUG
        secure = secure || (parts.scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host))
        #endif
        guard secure else { throw VoiceFailure("暂时无法确认账号删除，请稍后重试。") }
        let result = try await AppleFamilyIdentity.post(to: origin, endpoint: "account", path: "deletion-status",
                                                        body: requestBody(String(components[1])))
        switch result["status"] as? String {
        case "deleted":
            accept()
            return true
        case "unconfirmed":
            UserDefaults.standard.removeObject(forKey: requestKey)
            return false
        default:
            throw VoiceFailure("家庭服务尚未确认删除，请重试。")
        }
    }

    static func accept() {
        UserDefaults.standard.set(true, forKey: key)
        UserDefaults.standard.removeObject(forKey: requestKey)
    }

    static func finish(_ wipe: @MainActor () throws -> Void) throws {
        try wipe()
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// Kept for a future Family Sharing flow. No production view exposes these actions.
@MainActor
enum FamilyInvitationService {
    static func invite(registration: String, client: FamilyVoiceClient = .shared) async throws -> String {
        let session = try await client.object("/session")
        let familyID = try voiceField("familyId", in: session)
        let result = try await client.object("/families/" + familyID + "/invites", "POST",
            ["registrationId": registration.trimmingCharacters(in: .whitespacesAndNewlines)])
        return try voiceField("invitation", in: result)
    }

    static func join(origin: URL, assertion: String, nonce: String, invitation: String) async throws -> [String: Any] {
        guard origin == FamilyServiceConfiguration.origin else { throw VoiceFailure("暂时无法连接家庭功能。") }
        return try await AppleFamilyIdentity.post(to: origin, path: "apple",
            body: ["identityToken": assertion, "nonce": nonce, "intent": "join", "invitation": invitation])
    }
}

@MainActor
extension FamilyVoiceClient {
    func validateCatalogAppleCredential() async {
        guard let user = catalogUser else { return }
        let provider = ASAuthorizationAppleIDProvider()
        guard let status = try? await provider.credentialState(forUserID: user), catalogUser == user else { return }
        if status == .revoked || status == .notFound || status == .transferred { signOut() }
    }
}

@MainActor
struct FamilySignInView: View {
    static var isConfigured: Bool { AppleFamilyIdentity.origin != nil }
    let onAccountDeleted: (@MainActor () throws -> Void)?
    @ObservedObject private var family = FamilyVoiceClient.shared
    @AppStorage(AccountDeletionLocalCleanup.key) private var pendingLocalCleanup = false
    @State private var registration = ""
    @State private var challenge: String?
    @State private var loadingChallenge = false
    @State private var cloudUnavailable = false
    @State private var notice = ""
    @State private var busy = false
    @State private var task: Task<Void, Never>?
    @State private var confirmDeletion = false
    @State private var confirmPermanentDeletion = false
    @State private var deletingAccount = false

    init(onAccountDeleted: (@MainActor () throws -> Void)? = nil) {
        self.onAccountDeleted = onAccountDeleted
    }

    var body: some View {
        Form {
            if pendingLocalCleanup, let onAccountDeleted {
                Button("重试清除本机档案", role: .destructive) {
                    finishLocalCleanup(onAccountDeleted)
                }
                .disabled(busy)
            } else if family.connected {
                Section("Apple 账号") {
                    Button("退出登录", action: signOut)
                    if onAccountDeleted != nil, family.canManageVoices { accountDeletionButton }
                }
            } else {
                signInSection
            }
            if !notice.isEmpty { Text(notice).accessibilityLabel("状态：" + notice) }
            if busy { ProgressView("处理中") }
        }
        .privacySensitive()
        .navigationTitle("家庭账号")
        .alert("永久删除这个账号？", isPresented: $confirmPermanentDeletion) {
            Button("永久删除", role: .destructive) { deleteAccount() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后无法恢复。其他仍在家庭里的成年成员保留家庭共享数据。")
        }
        .task { await prepareCloudChallenge() }
        .onDisappear { if !deletingAccount { task?.cancel() } }
    }

    private var signInSection: some View {
        Section("Apple 账号") {
            Text(family.catalogSignedIn ? "已登录，全部内置绘本已解锁。" : "登录后可收听全部 \(ReadAlongBook.shelf.count) 本内置绘本。")
            if loadingChallenge {
                ProgressView("正在准备 Apple 登录")
            } else {
                appleButton
                if cloudUnavailable {
                    Text("家庭云功能暂不可用。Apple 登录后仍可收听内置绘本。")
                        .font(.footnote)
                    if AppleFamilyIdentity.origin != nil {
                        Button("重试连接家庭功能") { perform { await prepareCloudChallenge() } }
                            .disabled(busy)
                    }
                } else if family.catalogSignedIn {
                    Text("家庭声音和创作需要额外完成成年身份核验。")
                        .font(.footnote)
                }
            }
            if !registration.isEmpty {
                Text("成年身份核验登记编号").font(.footnote)
                Text(registration).font(.caption.monospaced()).textSelection(.enabled)
            }
            if family.catalogSignedIn { Button("退出登录", action: signOut) }
        }
    }

    private var appleButton: some View {
        SignInWithAppleButton(.continue) { request in
            if let challenge {
                request.nonce = SHA256.hash(data: Data(challenge.utf8))
                    .map { String(format: "%02x", $0) }.joined()
            }
        } onCompletion: { result in
            guard case let .success(authorization) = result,
                  let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
                notice = "登录未完成，可以重试。"
                return
            }
            let nonce = challenge
            challenge = nil
            perform {
                try family.rememberCatalogUser(credential.user)
                if let origin = AppleFamilyIdentity.origin, let nonce, let data = credential.identityToken,
                   let assertion = String(data: data, encoding: .utf8) {
                    do { try await signIn(origin: origin, challenge: nonce, token: assertion) }
                    catch is CancellationError { throw CancellationError() }
                    catch { notice = "Apple 已登录，家庭云功能暂不可用。"; cloudUnavailable = true }
                }
                if !family.connected { await prepareCloudChallenge() }
            }
        }
        .frame(height: 48)
        .disabled(busy)
    }

    private var accountDeletionButton: some View {
        Button("删除账号", role: .destructive) { confirmDeletion = true }
            .disabled(busy)
            .confirmationDialog("删除账号和这台设备上的学习档案？", isPresented: $confirmDeletion, titleVisibility: .visible) {
                Button("继续删除", role: .destructive) { confirmPermanentDeletion = true }
                Button("取消", role: .cancel) {}
            } message: {
                Text("你的学习记录、主人公形象和本机绘本将被清除。你的家庭音色将停用并安排清理。")
            }
    }

    private func prepareCloudChallenge() async {
        guard !family.connected, let origin = AppleFamilyIdentity.origin else {
            cloudUnavailable = AppleFamilyIdentity.origin == nil
            return
        }
        loadingChallenge = true
        defer { loadingChallenge = false }
        do {
            let response = try await AppleFamilyIdentity.post(to: origin, path: "nonce", body: [:])
            try Task.checkCancellation()
            challenge = try voiceField("nonce", in: response)
            cloudUnavailable = false
        } catch is CancellationError {} catch {
            challenge = nil
            cloudUnavailable = true
        }
    }

    private func signOut() {
        perform {
            if family.connected { _ = try? await family.object("/sessions/current", "DELETE") }
            family.signOut()
            registration = ""
            challenge = nil
            await prepareCloudChallenge()
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        notice = ""
        task = Task { @MainActor in
            defer { busy = false }
            do { try await operation() }
            catch is CancellationError {}
            catch { notice = error.localizedDescription }
        }
    }

    private func deleteAccount() {
        guard !busy, let onAccountDeleted else { return }
        let request = UUID().uuidString.lowercased()
        deletingAccount = true
        perform {
            AccountDeletionLocalCleanup.requestInFlight = true
            defer {
                AccountDeletionLocalCleanup.requestInFlight = false
                deletingAccount = false
            }
            let body = AccountDeletionLocalCleanup.requestBody(request)
            let origin = family.address
            _ = try await family.object("/account/deletion-requests", "POST", body)
            AccountDeletionLocalCleanup.retainRequest(request, origin: origin)
            do {
                let result = try await family.object("/account/me", "DELETE", body)
                guard result["status"] as? String == "deleted" else {
                    throw VoiceFailure("家庭服务尚未确认删除，请重试。")
                }
                AccountDeletionLocalCleanup.accept()
            } catch {
                guard try await AccountDeletionLocalCleanup.recoverReceipt() else { throw error }
            }
            family.signOut()
            registration = ""
            notice = "账号已删除。家庭声音如有待清理内容，将由服务端继续处理。"
            finishLocalCleanup(onAccountDeleted)
        }
    }

    private func finishLocalCleanup(_ wipe: @MainActor () throws -> Void) {
        do { try AccountDeletionLocalCleanup.finish(wipe) }
        catch { notice = "账号已删除。本机档案清理遇到问题，请重试。" }
    }

    private func signIn(origin: URL, challenge: String, token: String) async throws {
        let body = ["identityToken": token, "nonce": challenge, "intent": "create"]
        let result = try await AppleFamilyIdentity.post(to: origin, path: "apple", body: body)
        try Task.checkCancellation()
        if let token = result["token"] as? String {
            try await family.connect(token: token)
            registration = ""
            notice = "已连接家庭账号。"
        } else {
            registration = try voiceField("registrationId", in: result)
            notice = "书库已解锁。请本人完成成年身份核验，之后重新登录以启用家庭云功能。"
        }
    }

}
