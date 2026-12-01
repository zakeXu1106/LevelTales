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

    static func post(to url: URL, path: String, body: [String: String]) async throws -> [String: Any] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 20
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: IdentityRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url.appendingPathComponent("v1").appendingPathComponent("sessions").appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = try JSONEncoder().encode(body)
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
struct FamilySignInView: View {
    static var isConfigured: Bool { AppleFamilyIdentity.origin != nil }
    @ObservedObject private var family = FamilyVoiceClient.shared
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

    var body: some View {
        Form {
            if family.connected {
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
        .onChange(of: intent) { _, _ in challenge = nil }
        .onDisappear { task?.cancel() }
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
