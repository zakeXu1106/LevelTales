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
    // Fix the recipient of the Apple identity token to a deployment-controlled HTTPS origin.
    static var origin: URL? {
        guard let string = Bundle.main.object(forInfoDictionaryKey: "FamilyIdentityServiceURL") as? String,
              let parts = URLComponents(string: string), parts.scheme == "https",
              let host = parts.host, !host.isEmpty, parts.password == nil, parts.user == nil,
              parts.fragment == nil, parts.query == nil, ["", "/"].contains(parts.path) else { return nil }
        return parts.url
    }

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
            throw VoiceFailure("家庭身份服务未能确认本次请求。请检查服务配置或领取新邀请后重试。")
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
        guard secure else { throw VoiceFailure("无法验证账号删除服务的地址。") }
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

@MainActor
struct FamilySignInView: View {
    static var isConfigured: Bool { AppleFamilyIdentity.origin != nil }
    let onAccountDeleted: (@MainActor () throws -> Void)?
    @ObservedObject private var family = FamilyVoiceClient.shared
    @AppStorage(AccountDeletionLocalCleanup.key) private var pendingLocalCleanup = false
    @State private var intent = "signIn"
    @State private var invitation = ""
    @State private var registration = ""
    @State private var recipient = ""
    @State private var issuedInvitation = ""
    @State private var challenge: String?
    @State private var notice = ""
    @State private var busy = false
    @State private var task: Task<Void, Never>?
    @State private var confirmLeave = false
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
                Section("家庭成员") {
                    TextField("对方本次登记编号", text: $recipient)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("为此人生成 15 分钟邀请") { perform { try await invite() } }
                        .disabled(recipient.isEmpty || busy)
                    if !issuedInvitation.isEmpty {
                        Text(issuedInvitation).font(.caption.monospaced()).textSelection(.enabled)
                        Text("请私下交给登记编号的本人。").font(.footnote)
                    }
                }
                Button("退出本人会话") {
                    perform {
                        _ = try await family.object("/sessions/current", "DELETE")
                        family.disconnect()
                        issuedInvitation = ""
                    }
                }
                Button("退出此家庭", role: .destructive) { confirmLeave = true }
                    .confirmationDialog("退出会使本人音色停用并开始清理。", isPresented: $confirmLeave) {
                        Button("退出家庭并停用音色", role: .destructive) {
                            perform {
                                let session = try await family.object("/session")
                                let id = try voiceField("familyId", in: session)
                                _ = try await family.object("/families/" + id + "/membership/me", "DELETE")
                                family.disconnect()
                                issuedInvitation = ""
                            }
                        }
                    }
                if onAccountDeleted != nil, family.canManageVoices {
                    Button("删除账号", role: .destructive) { confirmDeletion = true }
                        .disabled(busy)
                        .confirmationDialog("删除账号和这台设备上的学习档案？", isPresented: $confirmDeletion, titleVisibility: .visible) {
                            Button("继续删除", role: .destructive) { confirmPermanentDeletion = true }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("你的学习记录、主人公形象和本机绘本将被清除。你的家庭音色将停用并安排清理。")
                        }
                }
            } else if let origin = AppleFamilyIdentity.origin {
                Section("本人家庭账号") {
                    Picker("办理事项", selection: $intent) {
                        Text("登录或登记").tag("signIn")
                        Text("创建家庭").tag("create")
                        Text("接受邀请").tag("join")
                    }
                    if intent == "join" {
                        SecureField("本人收到的邀请", text: $invitation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Text("将 Apple 身份断言发送至 " + (origin.host ?? "") + "。首次登记后，请由核验人员确认本人已成年。")
                        .font(.footnote)
                    if let challenge {
                        SignInWithAppleButton(.continue) { request in
                            request.nonce = SHA256.hash(data: Data(challenge.utf8))
                                .map { String(format: "%02x", $0) }.joined()
                        } onCompletion: { result in
                            switch result {
                            case .failure:
                                self.challenge = nil
                                notice = "登录已结束，可重新开始。"
                            case .success(let auth):
                                guard let credential = auth.credential as? ASAuthorizationAppleIDCredential,
                                      let data = credential.identityToken, let token = String(data: data, encoding: .utf8) else {
                                    self.challenge = nil
                                    notice = "未收到 Apple 身份断言。"
                                    return
                                }
                                self.challenge = nil
                                perform { try await signIn(origin: origin, challenge: challenge, token: token) }
                            }
                        }
                        .frame(height: 48)
                    } else {
                        Button("准备使用 Apple 登录") {
                            perform {
                                let response = try await AppleFamilyIdentity.post(to: origin, path: "nonce", body: [:])
                                challenge = try voiceField("nonce", in: response)
                            }
                        }
                        .disabled(busy || (intent == "join" && invitation.isEmpty))
                    }
                }
                if !registration.isEmpty {
                    Section("本人的登记编号") {
                        Text(registration).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            } else {
                Text("此安装包尚未配置 Apple 家庭登录。在「家庭声音」可使用私有测试服务发放的本人会话。")
            }
            if !notice.isEmpty { Text(notice).accessibilityLabel("状态：" + notice) }
            if busy { ProgressView("处理中") }
        }
        .privacySensitive()
        .navigationTitle("家庭账号与邀请")
        .alert("永久删除这个账号？", isPresented: $confirmPermanentDeletion) {
            Button("永久删除", role: .destructive) { deleteAccount() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后无法恢复。其他仍在家庭里的成年成员保留家庭共享数据。")
        }
        .onChange(of: intent) { _, _ in challenge = nil }
        .onDisappear { if !deletingAccount { task?.cancel() } }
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
            family.disconnect()
            issuedInvitation = ""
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
        let body = ["identityToken": token, "nonce": challenge, "intent": intent, "invitation": invitation]
        let result = try await AppleFamilyIdentity.post(to: origin, path: "apple", body: body)
        try Task.checkCancellation()
        if let token = result["token"] as? String {
            try await family.connect(address: origin.absoluteString, token: token)
            registration = ""
            invitation = ""
            notice = "已连接家庭账号。"
        } else {
            registration = try voiceField("registrationId", in: result)
            notice = result["status"] as? String == "chooseFamily"
                ? "核验已通过。请选择创建家庭或接受邀请，再次登录。"
                : "请本人向核验人员出示登记编号并完成成年身份核验，完成后再次登录。"
        }
    }

    private func invite() async throws {
        let session = try await family.object("/session")
        let familyID = try voiceField("familyId", in: session)
        let result = try await family.object("/families/" + familyID + "/invites", "POST",
                                             ["registrationId": recipient.trimmingCharacters(in: .whitespacesAndNewlines)])
        issuedInvitation = try voiceField("invitation", in: result)
    }
}
