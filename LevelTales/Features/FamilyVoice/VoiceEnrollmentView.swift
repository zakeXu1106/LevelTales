import Combine
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

private enum Clip: String, CaseIterable, Identifiable {
    case challenge, statement, sample
    var id: Self { self }
    var title: String {
        switch self {
        case .challenge: "本人挑战录音"
        case .statement: "授权声明录音"
        case .sample: "声音样本"
        }
    }
}

@MainActor
private final class EnrollmentRecorder: ObservableObject {
    @Published private(set) var active: Clip?
    @Published private(set) var level: Float = 0
    @Published private(set) var clipping = false
    @Published private(set) var clips: [Clip: Data] = [:]
    private var recorder: AVAudioRecorder?
    private var file: URL?
    private var timer: Task<Void, Never>?
    private var epoch = UUID()
    private let scratch = FileManager.default.temporaryDirectory.appending(path: "FamilyVoiceEnrollment", directoryHint: .isDirectory)

    init() {
        // Clear files left behind if the process was interrupted during recording.
        try? FileManager.default.removeItem(at: scratch)
    }

    func start(_ clip: Clip) async throws {
        let generation = epoch
        guard await AVAudioApplication.requestRecordPermission() else {
            throw VoiceFailure("请在系统设置中允许使用麦克风。")
        }
        try Task.checkCancellation()
        guard epoch == generation, active == nil else { throw CancellationError() }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        let path = scratch.appending(path: UUID().uuidString + ".wav")
        file = path
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true,
                                                   attributes: [.protectionKey: FileProtectionType.complete])
            let recording = try AVAudioRecorder(url: path, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ])
            guard recording.prepareToRecord() else { throw VoiceFailure("无法创建录音文件。") }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: path.path)
            recording.isMeteringEnabled = true
            guard recording.record(forDuration: 60) else { throw VoiceFailure("麦克风暂时不可用。") }
            clips[clip] = nil
            recorder = recording
            active = clip
            timer = Task { [weak self] in
                while !Task.isCancelled, recording.isRecording {
                    recording.updateMeters()
                    let power = recording.averagePower(forChannel: 0)
                    self?.level = min(1, max(0, (power + 58) / 58))
                    self?.clipping = recording.peakPower(forChannel: 0) > -2
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                }
                if !Task.isCancelled { try? self?.finish() }
            }
        } catch { releaseFile(); throw error }
    }

    func finish() throws {
        guard let clip = active, let file else { return }
        recorder?.stop()
        defer { releaseFile() }
        clips[clip] = try Self.read(file)
    }

    func loadSample(from url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        clips[.sample] = try Self.read(url)
    }

    private static func read(_ url: URL) throws -> Data {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let maxBytes = 6 * 1024 * 1024
        guard let data = try input.read(upToCount: maxBytes + 1), (1...maxBytes).contains(data.count) else {
            throw VoiceFailure("请选择 6 MB 以内的单声道 WAV 文件。")
        }
        return data
    }

    func clear() {
        epoch = UUID()
        recorder?.stop()
        releaseFile()
        clips.removeAll()
    }

    private func releaseFile() {
        timer?.cancel()
        timer = nil
        recorder = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        if active != nil { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        active = nil
        level = 0
        clipping = false
    }
}

struct VoiceEnrollmentView: View {
    var replaceVoiceID: String? = nil
    @ObservedObject private var client = FamilyVoiceClient.shared
    @StateObject private var recorder = EnrollmentRecorder()
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var challengeID: String?
    @State private var providerMode: String?
    @State private var statementVersion = ""
    @State private var phrase = ""
    @State private var statement = ""
    @State private var relation: VoiceRelation
    @State private var comparison = ""
    @State private var label = ""
    @State private var confirmed = false
    @State private var importer = false
    @State private var operation: Task<Void, Never>?
    @State private var operationID = UUID()
    @State private var problem: String?
    @State private var job: String?
    @State private var consentID: String?

    init(replaceVoiceID: String? = nil, initialRelation: VoiceRelation = .other) {
        self.replaceVoiceID = replaceVoiceID
        _relation = State(initialValue: initialRelation)
    }

    var body: some View {
        Form {
            if let job {
                VoiceJobView(jobID: job) { _ in Task { try? await client.refresh() } }
                Button("返回声音列表") { dismiss() }
            } else {
                Section("声音本人授权") {
                    Text("免费体验含 1 位家人、同一人 2 次重录、《龟兔赛跑》家庭版和首本 AI 绘本各一次配音。")
                    Text("本人声明与样本供家庭服务审核人员核验，审核和建模期间可退出，稍后从声音管理查看进度。")
                    Text("仅限成年家庭成员为本人操作。录音会传到当前的私有家庭服务。已启用的声音可在多本家庭绘本中使用。")
                    if providerMode == "fixture" {
                        Text("当前服务使用固定测试音效。")
                    } else if providerMode == "cosyvoice" {
                        Text("家庭服务会将声音样本交给阿里云百炼创建供本家庭使用的声音模型。")
                    }
                    Text("本人可以删除样本、音色或撤销授权。本机立即停用已撤销的音轨。其他正在离线的设备在重新联网核验或离线授权到期后停用，最长 7 天。未提交的录音会在离开本页时清除。")
                    Picker("和孩子的关系", selection: $relation) {
                        ForEach(VoiceRelation.allCases) { item in Text(item.label).tag(item) }
                    }
                    TextField("音色名称（选填）", text: $label)
                    Toggle("我是声音本人，已成年，同意上述用途及本次录音上传", isOn: $confirmed)
                        .onChange(of: confirmed) { if !confirmed { reset() } }
                }
                if confirmed {
                    Section("本次授权") {
                        Button(challengeID == nil ? "开始本人验证" : "重新获取挑战") {
                            run { try await getChallenge() }
                        }.disabled(operation != nil)
                        if challengeID != nil {
                            Text(phrase)
                            capture(.challenge)
                            Text(statement)
                            capture(.statement)
                        }
                    }
                    if challengeID != nil {
                        Section("声音样本") {
                            if !comparison.isEmpty {
                                Text("请用约 15–20 秒朗读以下文字。为便于试听对比，服务会临时保留原声，启用后清理，试听完成前最长保留 30 分钟。")
                                Text(comparison).font(.body)
                            } else {
                                Text("在安静环境中朗读 10–60 秒。")
                            }
                            capture(.sample)
                            if ProductScope.current.learningEnabled {
                                Button("导入本人样本") { importer = true }
                                    .disabled(recorder.active != nil || operation != nil)
                            }
                        }
                        Text(replaceVoiceID == nil ? "提交将占用 1 个家庭音色名额。" : "重录沿用原音色名额，新音色启用后才撤回原音色。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button(providerMode == "fixture" ? "提交授权并建立测试音色" : "同意百炼处理并建立家庭音色") { run { try await submit() } }
                            .disabled(recorder.clips.count != 3 || recorder.active != nil || operation != nil ||
                                      label.count > 40)
                    }
                }
                if operation != nil { ProgressView() }
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .storyFormStyle()
        .navigationTitle("添加我的声音")
        .fileImporter(isPresented: $importer, allowedContentTypes: [.wav]) { result in
            do { try recorder.loadSample(from: result.get()) }
            catch let error as CocoaError where error.code == .userCancelled {}
            catch { problem = error.localizedDescription }
        }
        .onDisappear { reset() }
        .onChange(of: client.generation) { reset(); dismiss() }
        .onChange(of: phase) { _, state in if state == .background { reset() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { _ in
            if recorder.active != nil { reset(); problem = "录音已中断，请重新开始验证。" }
        }
    }

    @ViewBuilder private func capture(_ clip: Clip) -> some View {
        VStack {
        HStack {
            Text(clip.title)
            Spacer()
            if recorder.clips[clip] != nil { Image(systemName: "checkmark.circle").accessibilityLabel("已准备") }
            Button(recorder.active == clip ? "停止" : "录制") {
                run {
                    if recorder.active == clip { try recorder.finish() }
                    else { try await recorder.start(clip) }
                }
            }
            .buttonStyle(.bordered)
            .disabled(operation != nil || (recorder.active != nil && recorder.active != clip) ||
                      (consentID != nil && clip != .sample))
        }
        if recorder.active == clip {
            ProgressView(value: Double(recorder.level)).accessibilityLabel("录音电平")
            if recorder.clipping { Text("声音较响，请离麦克风远一些。").font(.caption) }
        }
        }
    }

    private func getChallenge() async throws {
        recorder.clear()
        challengeID = nil
        providerMode = nil
        consentID = nil
        let payload: [String: Any] = replaceVoiceID.map { ["replaceVoiceId": $0] } ?? [:]
        let response = try await client.object("/voice-consents/challenges", "POST", payload)
        guard let mode = response["mode"] as? String, ["fixture", "cosyvoice"].contains(mode),
              let words = response["phrase"] as? String, let terms = response["statement"] as? String else {
            throw VoiceFailure("无法确认声音服务及本次授权内容，请稍后重试。")
        }
        providerMode = mode
        statementVersion = try voiceField("statementVersion", in: response)
        phrase = words
        statement = terms
        comparison = response["comparisonText"] as? String ?? ""
        challengeID = try voiceField("challengeId", in: response)
    }

    private func upload(_ clip: Clip, challenge: String) async throws -> String {
        guard let bytes = recorder.clips[clip] else { throw VoiceFailure("录音未就绪。") }
        var body: [String: Any] = ["purpose": clip.rawValue, "audioBase64": bytes.base64EncodedString()]
        if clip != .sample { body["challengeId"] = challenge }
        return try voiceField("assetId", in: await client.object("/uploads", "POST", body))
    }

    private func submit() async throws {
        guard confirmed, let challenge = challengeID, let providerMode else { return }
        let consent: String
        if let consentID { consent = consentID }
        else {
            let evidence = try await upload(.challenge, challenge: challenge)
            let terms = try await upload(.statement, challenge: challenge)
            let response = try await client.object("/voice-consents", "POST", [
                "challengeId": challenge, "challengeAssetId": evidence, "statementAssetId": terms,
                "statementVersion": statementVersion, "selfConfirmed": true, "providerMode": providerMode
            ])
            consent = try voiceField("consentId", in: response)
            consentID = consent
        }
        let sample = try await upload(.sample, challenge: challenge)
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        var body: [String: Any] = [
            "consentId": consent, "sampleAssetId": sample, "label": name.isEmpty ? relation.label : name,
            "selfConfirmed": true, "providerMode": providerMode
        ]
        if !comparison.isEmpty {
            body["comparisonRelation"] = relation.rawValue
            body["keepOriginalForComparison"] = true
        }
        if let replaceVoiceID { body["replaceVoiceId"] = replaceVoiceID }
        let result = try await client.object("/voices", "POST", body)
        job = try voiceField("jobId", in: result)
        recorder.clear()
        try await client.refresh()
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        problem = nil
        let id = UUID()
        operationID = id
        operation = Task {
            defer { if operationID == id { operation = nil } }
            do { try await work() }
            catch is CancellationError {}
            catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func reset() {
        operation?.cancel()
        operationID = UUID()
        operation = nil
        recorder.clear()
        challengeID = nil
        providerMode = nil
        consentID = nil
        comparison = ""
    }
}
