import Combine
import AVFoundation
import SwiftUI

struct FamilyVoiceView: View {
    var requireService = false
    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @State private var busy = false
    @State private var message: String?
    @State private var pendingConsents: [String] = []
    @State private var deletionJob: String?

    var body: some View {
        #if DEBUG
        if ProductScope.current.localPreview && !requireService {
            PreviewVoices()
        } else {
            serviceView
        }
        #else
        serviceView
        #endif
    }

    private var serviceView: some View {
        Form {
            StoryFeatureHeader(action: .family, title: "用熟悉的声音说晚安",
                               detail: "添加家人的声音，给宝贝讲睡前故事。")
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if client.connected {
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
                Text("请先使用 Apple 登录，并完成本人的成年身份核验。")
                NavigationLink("使用 Apple 登录") { FamilySignInView() }
            }
            if busy { ProgressView() }
            if let message { Text(message).foregroundStyle(.red) }
        }
        .storyFormStyle()
        .navigationTitle("爸妈的声音")
        .task(id: client.generation) {
            pendingConsents = []
            deletionJob = nil
            if client.connected { await refresh() }
        }
        .task(id: client.connected && phase == .active) {
            if client.connected && phase == .active { await refresh() }
        }
        .refreshable { await refresh() }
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
    case "needs_recording": "需重录"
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
    @State private var retryNotice: String?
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
            if let retryNotice {
                Label(retryNotice, systemImage: "wifi.exclamationmark")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let errorText {
                Text(errorText).foregroundStyle(.red)
            }
            if errorText != nil || retryNotice != nil {
                Button("重新查询") { refreshID = UUID() }
            }
        }
        .task(id: jobID + refreshID.uuidString + String(phase == .active) + client.generation.uuidString) {
            guard client.connected && phase == .active else { return }
            errorText = nil
            retryNotice = nil
            defer { retryNotice = nil }
            var delay = 1
            var consecutiveFailures = 0
            while !Task.isCancelled {
                do {
                    let update = try await client.job(jobID)
                    job = update
                    consecutiveFailures = 0
                    retryNotice = nil
                    errorText = nil
                    if update.finished { onFinish(update); break }
                    try await Task.sleep(for: .seconds(delay))
                    delay = min(5, delay + 1)
                } catch is CancellationError {
                    break
                } catch {
                    if !client.connected || phase != .active {
                        errorText = error.localizedDescription
                        break
                    }
                    consecutiveFailures += 1
                    if let retryDelay = ReadAlongPollBackoff.delaySeconds(forFailureCount: consecutiveFailures) {
                        retryNotice = "网络波动，正在自动重连…（第 \(consecutiveFailures)/\(ReadAlongPollBackoff.maxConsecutiveFailures) 次）"
                        do {
                            try await Task.sleep(for: .seconds(retryDelay))
                        } catch {
                            break
                        }
                        continue
                    }
                    retryNotice = nil
                    errorText = error.localizedDescription
                    break
                }
            }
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
    @State private var heardOriginal = false
    @State private var originalPlaying = false
    @State private var busy = false
    @State private var message: String?
    @State private var destructive: String?
    @State private var pendingJob: String?
    @State private var shareURL: URL?
    @State private var confirmShare = false
    @Environment(\.scenePhase) private var phase
    private var voice: FamilyVoice? { client.voices.first { $0.id == voiceID } }

    var body: some View {
        detailForm
        .storyFormStyle()
        .navigationTitle("音色详情")
        .confirmationDialog(destructive == "sample" ? "删除样本后，已授权音色仍可使用。" : "立即停用声音，清理家中服务的样本与音轨，并请求真实删除已建立的云端模型。其他离线设备可能继续播放至许可到期，最长 7 天。删除结果可在此页查看。", isPresented: Binding(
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
        .alert("分享 AI 合成片段？", isPresented: $confirmShare) {
            Button("创建链接") { createShare() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("持有链接的人可在 15 分钟内试听 AI 合成片段。页面不包含孩子信息或原声录音。")
        }
        .task { try? await client.refresh() }
        .onChange(of: phase) { _, value in if value != .active { stopPreview() } }
        .onChange(of: client.generation) { stopPreview(); heard = false; heardOriginal = false; shareURL = nil }
        .onDisappear { stopPreview() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { _ in stopPreview() }
    }

    private var detailForm: some View {
        Form {
            if let voice {
                LabeledContent(voice.label, value: voiceStatus(voice.status, mode: voice.mode))
                if let relation = voice.relation { LabeledContent("关系", value: relation.label) }
                if voice.owned && voice.status == "needs_recording" {
                    Text("供应商已找不到该模型，旧旁白已停用。重录后可生成新版本。")
                    NavigationLink("重新录制") { VoiceEnrollmentView() }
                }
                if voice.owned {
                    previewSection(voice)
                    shareSection(voice)
                    deletionReceiptSection(voice)
                    voiceJobSection(voice)
                    authorizationSection(voice)
                }
            } else { Text("当前会话无法查看此音色。") }
            if let message { Text(message).foregroundStyle(.red) }
        }
    }

    private func canRetake(_ voice: FamilyVoice) -> Bool {
        if voice.replacesVoiceId != nil || client.voices.contains(where: { $0.replacesVoiceId == voice.id }) {
            return false
        }
        guard let remaining = voice.retakesRemaining else { return true }
        return remaining > (voice.retakesReserved ?? 0)
    }

    @ViewBuilder private func previewSection(_ voice: FamilyVoice) -> some View {
        if ["preview_ready", "active", "inactive"].contains(voice.status) {
            if let left = voice.retakesRemaining {
                let reserved = voice.retakesReserved ?? 0
                if reserved > 0 {
                    Text("免费重录可用 \(max(0, left - reserved)) 次，待确认 \(reserved) 次。放弃候选声音会释放占用。")
                        .font(.footnote)
                } else {
                    Text(left > 0 ? "本人还可免费重录 \(left) 次，确认启用新声音才扣次。" : "免费重录已用完，可保留原声或撤回授权。")
                        .font(.footnote)
                }
            }
            if let script = voice.comparisonText {
                Section("同一段话，听听区别") {
                    Text("先对比音色和停顿。新版克隆试听末尾还会多讲一句小蜗牛的故事，听听问句自然吗？").font(.footnote)
                    Text(script)
                    HStack {
                        Button(originalPlaying && previewTask != nil ? "停止原声" : "我的原声") {
                            if originalPlaying && previewTask != nil { stopPreview() }
                            else { listen(voice, original: true) }
                        }
                        .disabled(voice.originalAvailable != true || busy)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        Button(!originalPlaying && previewTask != nil ? "停止克隆声" : "克隆声") {
                            if !originalPlaying && previewTask != nil { stopPreview() }
                            else { listen(voice) }
                        }
                        .disabled(busy)
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.bordered)
                    if voice.originalAvailable != true {
                        Text("原声试听已过期，仍可试听克隆声。").font(.caption)
                    }
                    if voice.mode == "fixture" {
                        Text("当前克隆声是测试音效。").font(.caption)
                    }
                    if canRetake(voice) {
                        NavigationLink("再录一次") { VoiceEnrollmentView(replaceVoiceID: voice.id) }
                    }
                }
            } else {
                Button(previewTask == nil ? (voice.mode == "fixture" ? "试听测试音效" : "试听家庭音色") : "停止试听") {
                    if previewTask == nil { listen(voice) } else { stopPreview() }
                }.disabled(busy)
            }
            if voice.status != "active" {
                if voice.replacesVoiceId != nil {
                    Text("启用后原声音将撤回，涉及 \(voice.replacementBooks ?? 0) 本绘本、\(voice.replacementTracks ?? 0) 个配音版本，含混合音轨。不会自动重新制作。")
                        .font(.footnote)
                    Button("放弃本次重录，保留原声音", role: .destructive) { destructive = "revoke" }
                }
                Button("我已试听，确认在家庭内启用") {
                    perform("/voices/" + voiceID + "/activate", body: ["previewConfirmed": true])
                }.disabled(!heard || busy || (voice.originalAvailable == true && !heardOriginal))
            } else {
                Button("暂停家庭使用") { perform("/voices/" + voiceID + "/deactivate") }
                if canRetake(voice) {
                    NavigationLink("重录这个声音") { VoiceEnrollmentView(replaceVoiceID: voice.id) }
                }
                if let entry = ReadAlongBook.shelf.first(where: { $0.versionID == ReadAlongBook.trialVersion }) {
                    NavigationLink("用这个声音讲《龟兔赛跑》") {
                        BookAudioSetup(book: VoiceBook(id: entry.id, versionID: entry.versionID, title: entry.title,
                            locale: entry.language, ageMonths: 0, pages: entry.pages.map { $0.text(language: entry.language) },
                            isTemplate: true, preferredVoiceID: voice.voiceRevisionId))
                    }
                }
            }
        }
    }

    @ViewBuilder private func shareSection(_ voice: FamilyVoice) -> some View {
        if voice.mode == "cosyvoice" && ["active", "preview_ready"].contains(voice.status) {
            Section("分享 AI 试听片段") {
                Button("创建 15 分钟试听链接") { confirmShare = true }.disabled(busy)
                if let shareURL {
                    ShareLink(item: shareURL, subject: Text("小芽伴读 · AI 合成试听"))
                }
            }
        }
    }

    @ViewBuilder private func deletionReceiptSection(_ voice: FamilyVoice) -> some View {
        if let receipt = voice.deletionReceipt {
            Section("删除回执") {
                if let requested = receipt.requestedAt {
                    LabeledContent("撤回时间", value: receiptDate(requested))
                }
                if let completed = receipt.deletedAt {
                    LabeledContent("清理完成", value: receiptDate(completed))
                }
                if voice.mode == "fixture" {
                    Text("这是模拟音色的删除记录。")
                } else if let confirmed = receipt.providerConfirmedAt, receipt.providerConfirmed {
                    LabeledContent("云端模型删除已核验", value: receiptDate(confirmed))
                } else {
                    Text("云端模型删除尚未核验。")
                }
                LabeledContent("请求编号", value: receipt.requestId).textSelection(.enabled)
                if let auditId = receipt.auditId {
                    LabeledContent("审计编号", value: auditId).textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder private func voiceJobSection(_ voice: FamilyVoice) -> some View {
        if let id = voice.deletionJobId ?? pendingJob {
            VoiceJobView(jobID: id) { _ in reload() }
        } else if let id = voice.jobId, ["cloning", "failed"].contains(voice.status) {
            VoiceJobView(jobID: id) { _ in reload() }
        }
    }

    @ViewBuilder private func authorizationSection(_ voice: FamilyVoice) -> some View {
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

    private func createShare() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let response = try await client.object("/voices/" + voiceID + "/share", "POST", ["confirmed": true])
                let path = try voiceField("path", in: response)
                guard path.hasPrefix("/voice-audition/"), let base = URL(string: client.address),
                      let url = URL(string: path, relativeTo: base)?.absoluteURL else {
                    throw VoiceFailure("试听链接暂时不可用。")
                }
                shareURL = url
            } catch is CancellationError {} catch { message = error.localizedDescription }
        }
    }

    private func receiptDate(_ seconds: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .shortened)
    }

    private func listen(_ voice: FamilyVoice, original: Bool = false) {
        stopPreview()
        originalPlaying = original
        if original { heardOriginal = false } else { heard = false }
        message = nil
        previewTask = Task {
            do {
                let audio = original ? try await client.originalPreview(voice) : try await client.preview(voice)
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
                let completed = ContinuousClock.now >= expected.advanced(by: .milliseconds(-80))
                if original { heardOriginal = completed } else { heard = completed }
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
