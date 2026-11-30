import SwiftUI

struct BookAudioSetup: View {
    let book: VoiceBook
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var selected = ""
    @State private var approved = false
    @State private var submitting = false
    @State private var pending: [String: String]?
    @State private var ready = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section("本次朗读的绘本") {
                Text(book.title).font(.headline)
                ForEach(Array(book.pages.enumerated()), id: \.offset) { page, text in
                    VStack(alignment: .leading) {
                        Text("第 \(page + 1) 页").font(.caption).foregroundStyle(.secondary)
                        Text(text)
                    }
                }
            }
            if !client.connected {
                Section { NavigationLink("连接私有家庭服务") { FamilyVoiceView() } }
            } else if !client.isParentSession {
                Text("请使用本家庭已核验的家长账号确认绘本版本。")
            } else {
                if let job = pending?["job"] {
                    VoiceJobView(jobID: job) { update in
                        if update.status == "succeeded", let edition = pending?["edition"] { publish(edition) }
                    }
                    Button("返回声音选择") { pending = nil }
                } else {
                    Section("有声版") {
                        if ready { Label("有声版可在共读页播放", systemImage: "checkmark.circle") }
                        if client.activeVoices.isEmpty {
                            NavigationLink("先添加并启用家庭声音") { FamilyVoiceView() }
                        } else {
                            Picker("家庭声音", selection: $selected) {
                                Text("请选择").tag("")
                                ForEach(client.activeVoices) { voice in Text(voice.label).tag(voice.voiceRevisionId) }
                            }
                            Toggle("我已审核以上每页文字，同意将此版本发送到私有服务生成家庭旁白", isOn: $approved)
                            Button("生成有声版") { Task { await generate() } }
                                .disabled(!approved || selected.isEmpty || submitting)
                        }
                        Text("本地测试服务生成短音效，可验证每一页的播放与授权。").font(.footnote)
                    }
                }
            }
            if submitting { ProgressView() }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .navigationTitle("家长生成有声版")
        .task(id: "\(client.generation)|\(client.connected)") {
            pending = nil
            approved = false
            selected = ""
            ready = false
            problem = nil
            guard client.connected else { return }
            do {
                try await client.refresh()
                if let preferred = book.preferredVoiceID,
                   let voice = client.activeVoices.first(where: { $0.id == preferred || $0.voiceRevisionId == preferred }) {
                    selected = voice.voiceRevisionId
                }
                pending = client.pending(for: book)
                if let edition = client.edition(book.id, book.versionID) {
                    _ = try await client.object("/editions/" + edition + "/manifest")
                    ready = true
                }
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }

    private func generate() async {
        guard !submitting, approved, client.isParentSession, client.activeVoices.contains(where: { $0.voiceRevisionId == selected }) else { return }
        submitting = true
        defer { submitting = false }
        do {
            problem = nil
            let revision = selected
            let version = try await client.approvedVersion(for: book)
            let result = try await client.object("/versions/" + version + "/editions", "POST", [
                "locale": book.locale, "voiceRevisionId": revision
            ])
            let edition = try voiceField("editionId", in: result)
            if result["status"] as? String == "ready" { publish(edition) }
            else {
                let ids = ["edition": edition, "job": try voiceField("jobId", in: result)]
                client.setPending(ids, book: book)
                pending = ids
            }
        } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    private func publish(_ edition: String) {
        client.remember(edition: edition, book: book)
        client.setPending(nil, book: book)
        pending = nil
        ready = true
    }
}
