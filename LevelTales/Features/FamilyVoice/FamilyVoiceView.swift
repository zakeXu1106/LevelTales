import AVFoundation
import SwiftUI

struct FamilyVoiceView: View {
    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @State private var address = ""
    @State private var token = ""
    @State private var busy = false
    @State private var message: String?
    @State private var pendingConsents: [String] = []
    @State private var deletionJob: String?

    var body: some View {
        Form {
            if client.connected {
                Section("已连接的私有服务") {
                    Text(client.address)
                    Button("断开本机会话") { client.disconnect() }
                }
                Section("家庭成员的声音") {
                    ForEach(client.voices) { voice in
                        NavigationLink {
                            VoiceDetail(voiceID: voice.id)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(voice.label)
                                Text(voiceStatus(voice.status, mode: voice.mode)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if client.voices.isEmpty { Text("家庭中还没有音色。") }
                    if client.canManageVoices {
                        NavigationLink("添加我的声音") { VoiceEnrollmentView() }
                        NavigationLink("我的角色用音授权") { CastGrantReviewView() }
                    }
                }
                if !pendingConsents.isEmpty {
                    Section("已授权、尚未建立音色") {
                        ForEach(pendingConsents, id: \.self) { id in
                            Button("撤销未使用的授权 " + String(id.prefix(6)), role: .destructive) {
                                act {
                                    let result = try await client.object("/voice-consents/" + id + "/revoke", "POST", [:])
                                    deletionJob = try voiceField("jobId", in: result)
                                    try await reload()
                                }
                            }
                        }
                    }
                }
                if let deletionJob { VoiceJobView(jobID: deletionJob) { _ in } }
            } else {
                Section("私有开发服务") {
                    Text("使用前请确认这是你信任的家庭服务。")
                    TextField("服务地址", text: $address)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    SecureField("本人短期会话令牌", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("连接") {
                        act {
                            try await client.connect(address: address, token: token)
                            token = ""
                        }
                    }.disabled(token.isEmpty || address.isEmpty || busy)
                }
            }
            NavigationLink("家庭账号与邀请") { FamilySignInView() }
            if busy { ProgressView() }
            if let message { Text(message).foregroundStyle(.red) }
        }
        .navigationTitle("家庭声音")
        .task(id: client.generation) {
            pendingConsents = []
            deletionJob = nil
            if client.connected { await refresh() }
        }
        .task(id: client.connected && phase == .active) {
            if client.connected && phase == .active { await refresh() }
        }
        .refreshable { await refresh() }
        .onDisappear { token = "" }
    }

    private func reload() async throws {
        guard client.connected && client.canManageVoices else { return }
        try await client.refresh()
        struct ConsentList: Decodable {
            struct Item: Decodable { let consentId: String; let status: String; let voiceId: String? }
            let consents: [Item]
        }
        let result = try await client.decode(ConsentList.self, "/voice-consents")
        pendingConsents = result.consents.filter { $0.voiceId == nil && $0.status == "verified" }.map(\.consentId)
    }

    private func refresh() async {
        do { try await reload() }
        catch is CancellationError {}
        catch { message = error.localizedDescription }
    }

    private func act(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { message = error.localizedDescription }
        }
    }
}

private func voiceStatus(_ status: String, mode: String?) -> String {
    switch status {
    case "cloning": mode == "fixture" ? "准备测试音色" : "正在创建家庭音色"
    case "preview_ready": "待本人试听"
    case "active": "家庭可使用"
    case "inactive": "已停用"
    case "revoked", "deleting": "已禁用，删除处理中"
    case "deleted": "已删除"
    case "failed": "创建失败"
    default: status
    }
}

struct VoiceJobView: View {
    let jobID: String
    let onFinish: (VoiceJob) -> Void
    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @State private var job: VoiceJob?
    @State private var errorText: String?
    @State private var refreshID = UUID()

    var body: some View {
        Section("任务进度") {
            if let job {
                Text(job.description)
                if !job.finished && job.total > 0 {
                    ProgressView(value: Double(min(job.completed, job.total)), total: Double(job.total))
                }
                if job.finished && job.retryable {
                    Button("重试未完成的部分") { change("retry") }
                } else if !job.finished && job.kind != "deletion" {
                    Button("取消任务", role: .destructive) { change("cancel") }
                }
            } else { ProgressView("查询进度") }
            if let errorText {
                Text(errorText).foregroundStyle(.red)
                Button("重新查询") { refreshID = UUID() }
            }
        }
        .task(id: jobID + refreshID.uuidString + String(phase == .active) + client.generation.uuidString) {
            guard client.connected && phase == .active else { return }
            errorText = nil
            do {
                var delay = 1
                while !Task.isCancelled {
                    let update = try await client.job(jobID)
                    job = update
                    if update.finished { onFinish(update); break }
                    try await Task.sleep(for: .seconds(delay))
                    delay = min(5, delay + 1)
                }
            } catch is CancellationError {} catch { errorText = error.localizedDescription }
        }
    }

    private func change(_ action: String) {
        Task {
            do {
                _ = try await client.object("/jobs/" + jobID + "/" + action, "POST", [:])
                refreshID = UUID()
            } catch { errorText = error.localizedDescription }
        }
    }
}

private struct VoiceDetail: View {
    let voiceID: String
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var preview: AVAudioPlayer?
    @State private var previewTask: Task<Void, Never>?
    @State private var heard = false
    @State private var busy = false
    @State private var message: String?
    @State private var destructive: String?
    @State private var pendingJob: String?
    @Environment(\.scenePhase) private var phase
    private var voice: FamilyVoice? { client.voices.first { $0.id == voiceID } }

    var body: some View {
        Form {
            if let voice {
                LabeledContent(voice.label, value: voiceStatus(voice.status, mode: voice.mode))
                if voice.owned {
                    if ["preview_ready", "active", "inactive"].contains(voice.status) {
                        Button(previewTask == nil ? (voice.mode == "fixture" ? "试听测试音效" : "试听家庭音色") : "停止试听") {
                            if previewTask == nil { listen(voice) } else { stopPreview() }
                        }.disabled(busy)
                        if voice.status != "active" {
                            Button("我已试听，确认在家庭内启用") {
                                perform("/voices/" + voiceID + "/activate", body: ["previewConfirmed": true])
                            }.disabled(!heard || busy)
                        } else {
                            Button("暂停家庭使用") { perform("/voices/" + voiceID + "/deactivate") }
                        }
                    }
                    if let id = voice.deletionJobId ?? pendingJob {
                        VoiceJobView(jobID: id) { _ in reload() }
                    } else if let id = voice.jobId, ["cloning", "failed"].contains(voice.status) {
                        VoiceJobView(jobID: id) { _ in reload() }
                    }
                    if !["deleted", "deleting", "revoked"].contains(voice.status) {
                        Section("本人授权") {
                            if voice.sourceAssetId != nil && voice.status != "cloning" {
                                Button("仅删除原始样本", role: .destructive) { destructive = "sample" }
                            }
                            Button("删除音色", role: .destructive) { destructive = "delete" }
                            Button("撤销我的授权", role: .destructive) { destructive = "revoke" }
                        }
                    }
                }
            } else { Text("当前会话无法查看此音色。") }
            if let message { Text(message).foregroundStyle(.red) }
        }
        .navigationTitle("音色详情")
        .confirmationDialog(destructive == "sample" ? "删除样本后，已授权音色仍可使用。" : "立即禁止播放，并清理音色及派生音频。", isPresented: Binding(
            get: { destructive != nil }, set: { if !$0 { destructive = nil } }
        ), titleVisibility: .visible) {
            if let voice, let action = destructive {
                Button("确认", role: .destructive) {
                    stopPreview()
                    if action == "sample", let asset = voice.sourceAssetId {
                        perform("/assets/" + asset, method: "DELETE")
                    } else if action == "revoke", let consent = voice.consentId {
                        perform("/voice-consents/" + consent + "/revoke")
                    } else if action == "delete" {
                        perform("/voices/" + voiceID, method: "DELETE")
                    }
                }
            }
        }
        .task { try? await client.refresh() }
        .onChange(of: phase) { _, value in if value != .active { stopPreview() } }
        .onChange(of: client.generation) { stopPreview(); heard = false }
        .onDisappear { stopPreview() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in stopPreview() }
    }

    private func listen(_ voice: FamilyVoice) {
        heard = false
        message = nil
        previewTask = Task {
            do {
                let audio = try await client.preview(voice)
                try Task.checkCancellation()
                let player = try AVAudioPlayer(data: audio)
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                guard player.play() else { throw VoiceFailure("试听音频无法播放。") }
                preview = player
                let expected = ContinuousClock.now.advanced(by: .seconds(player.duration))
                while player.isPlaying {
                    try await Task.sleep(for: .milliseconds(60))
                }
                try Task.checkCancellation()
                heard = ContinuousClock.now >= expected.advanced(by: .milliseconds(-80))
            } catch is CancellationError { return }
            catch { message = error.localizedDescription }
            preview = nil
            previewTask = nil
        }
    }

    private func stopPreview() {
        previewTask?.cancel()
        previewTask = nil
        preview?.stop()
        preview = nil
    }

    private func reload() { Task { try? await client.refresh() } }

    private func perform(_ path: String, method: String = "POST", body: [String: Any] = [:]) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                let result = try await client.object(path, method, method == "DELETE" ? nil : body)
                pendingJob = result["jobId"] as? String
                try await client.refresh()
            } catch { message = error.localizedDescription }
        }
    }
}
