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
    @Published private(set) var clips: [Clip: Data] = [:]
    private var recorder: AVAudioRecorder?
    private var file: URL?
    private var timer: Task<Void, Never>?
    private var epoch = UUID()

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
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("family-voice-" + UUID().uuidString).appendingPathExtension("wav")
        file = path
        do {
            let recording = try AVAudioRecorder(url: path, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ])
            guard recording.prepareToRecord() else { throw VoiceFailure("无法创建录音文件。") }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: path.path)
            guard recording.record(forDuration: 60) else { throw VoiceFailure("麦克风暂时不可用。") }
            clips[clip] = nil
            recorder = recording
            active = clip
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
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
    }
}

struct VoiceEnrollmentView: View {
    @ObservedObject private var client = FamilyVoiceClient.shared
    @StateObject private var recorder = EnrollmentRecorder()
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var challengeID: String?
    @State private var statementVersion = ""
    @State private var phrase = ""
    @State private var statement = ""
    @State private var label = ""
    @State private var confirmed = false
    @State private var importer = false
    @State private var operation: Task<Void, Never>?
    @State private var operationID = UUID()
    @State private var problem: String?
    @State private var job: String?
    @State private var consentID: String?

    var body: some View {
        Form {
            if let job {
                VoiceJobView(jobID: job) { _ in Task { try? await client.refresh() } }
                Button("返回声音列表") { dismiss() }
            } else {
                Section("声音本人授权") {
                    Text("仅限成年家庭成员为本人操作。录音会传到当前私有测试服务。测试服务使用固定音效，家人可以在多本绘本中复用已启用的声音。")
                    Text("本人可以删除样本、音色或撤销授权。撤销后会停止取流并清理派生音频，已发送的短缓冲可能播完。未提交的临时文件会在离开本页时清除。")
                    TextField("家庭称谓，例如妈妈", text: $label)
                    Toggle("我是声音本人，已成年，同意上述用途及本次录音上传", isOn: $confirmed)
                        .onChange(of: confirmed) { if !confirmed { reset() } }
                }
                if confirmed {
                    Section("本次授权") {
                        Button(challengeID == nil ? "开始本人验证" : "重新获取挑战") {
                            run { try await getChallenge() }
                        }.disabled(operation != nil || consentID != nil)
                        if challengeID != nil {
                            Text(phrase)
                            capture(.challenge)
                            Text(statement)
                            capture(.statement)
                        }
                    }
                    if challengeID != nil {
                        Section("声音样本") {
                            Text("在安静环境中朗读 10–60 秒。也可导入本人单独发声的 WAV，单声道、16 位 PCM，采样率 16–48 kHz。")
                            capture(.sample)
                            Button("导入本人样本") { importer = true }
                                .disabled(recorder.active != nil || operation != nil)
                        }
                        Button("提交授权并建立测试音色") { run { try await submit() } }
                            .disabled(recorder.clips.count != 3 || recorder.active != nil || operation != nil ||
                                      label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if operation != nil { ProgressView() }
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .navigationTitle("添加我的声音")
        .fileImporter(isPresented: $importer, allowedContentTypes: [.wav]) { result in
            do { try recorder.loadSample(from: result.get()) }
            catch let error as CocoaError where error.code == .userCancelled {}
            catch { problem = error.localizedDescription }
        }
        .onDisappear { reset() }
        .onChange(of: client.generation) { reset(); dismiss() }
        .onChange(of: phase) { _, state in if state == .background { reset() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            if recorder.active != nil { reset(); problem = "录音已中断，请重新开始验证。" }
        }
    }

    @ViewBuilder private func capture(_ clip: Clip) -> some View {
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
    }

    private func getChallenge() async throws {
        recorder.clear()
        challengeID = nil
        let response = try await client.object("/voice-consents/challenges", "POST", [:])
        guard response["mode"] as? String == "fixture",
              let words = response["phrase"] as? String, let terms = response["statement"] as? String else {
            throw VoiceFailure("此测试版仅支持本地测试声音服务。")
        }
        statementVersion = try voiceField("statementVersion", in: response)
        phrase = words
        statement = terms
        challengeID = try voiceField("challengeId", in: response)
    }

    private func upload(_ clip: Clip, challenge: String) async throws -> String {
        guard let bytes = recorder.clips[clip] else { throw VoiceFailure("录音未就绪。") }
        var body: [String: Any] = ["purpose": clip.rawValue, "audioBase64": bytes.base64EncodedString()]
        if clip != .sample { body["challengeId"] = challenge }
        return try voiceField("assetId", in: await client.object("/uploads", "POST", body))
    }

    private func submit() async throws {
        guard confirmed, let challenge = challengeID else { return }
        let consent: String
        if let consentID { consent = consentID }
        else {
            let evidence = try await upload(.challenge, challenge: challenge)
            let terms = try await upload(.statement, challenge: challenge)
            let response = try await client.object("/voice-consents", "POST", [
                "challengeId": challenge, "challengeAssetId": evidence, "statementAssetId": terms,
                "statementVersion": statementVersion, "selfConfirmed": true
            ])
            consent = try voiceField("consentId", in: response)
            consentID = consent
        }
        let sample = try await upload(.sample, challenge: challenge)
        let result = try await client.object("/voices", "POST", [
            "consentId": consent, "sampleAssetId": sample, "label": label, "selfConfirmed": true
        ])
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
        consentID = nil
    }
}
