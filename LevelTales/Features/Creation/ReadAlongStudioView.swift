import SwiftUI
import UIKit

private struct ReadAlongStoryJob: Decodable, Identifiable {
    struct Brief: Decodable {
        let theme: String
        let language: String
        let pageCount: Int
    }

    let id: String
    let state: String
    let title: String?
    let brief: Brief
    let pages: [String]
    let art: [Int]
    let error: String?
    let bookId: UUID?
    let versionId: UUID?
    let contentHash: String?
    let editionId: String?
    let audioJobId: String?

    var running: Bool { ["queued_text", "writing", "queued_art", "drawing", "audio"].contains(state) }
}

@MainActor
struct ReadAlongStudioView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var theme = ""
    @State private var character = ""
    @State private var language = "zh-Hans"
    @State private var pageCount = 8
    @State private var providerDisclosure = false
    @State private var jobs: [ReadAlongStoryJob] = []
    @State private var job: ReadAlongStoryJob?
    @State private var edited = [String]()
    @State private var narrator = ""
    @State private var problem: String?
    @State private var request = UUID()
    @State private var operation: Task<Void, Never>?
    @State private var savedVersion: UUID?
    @State private var allowance: ReadAlongAllowance?
    private let prompts = ["睡前", "动物", "日常习惯", "想象冒险", "节日", "哄睡安抚"]
    private static let route = "/read-along/stories"

    var body: some View {
        Form {
            if !client.connected || !client.isParentSession {
                NavigationLink("连接已核验的家庭账号") { FamilyVoiceView() }
            } else if let job {
                workflow(job)
            } else {
                creationForm
                if !jobs.isEmpty {
                    Section("我的创作") {
                        ForEach(jobs) { previous in
                            Button(previous.title ?? previous.brief.theme) { select(previous) }
                        }
                    }
                }
            }
            if operation != nil { ProgressView() }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .navigationTitle("AI 生成一本")
        .privacySensitive()
        .onDisappear { operation?.cancel(); operation = nil }
        .onChange(of: client.generation) {
            operation?.cancel()
            operation = nil
            job = nil
            jobs = []
            savedVersion = nil
            allowance = nil
            edited = []
            theme = ""
            character = ""
            request = UUID()
            providerDisclosure = false
            problem = nil
        }
        .task(id: client.isParentSession) {
            guard client.isParentSession else { return }
            await loadJobs()
            await loadAllowance()
        }
        .task(id: (job?.id ?? "") + "|" + (job?.state ?? "")) {
            if let job, job.running { await poll(job.id) }
            if let job, job.state == "ready", job.versionId != savedVersion, operation == nil {
                run { try await save(job) }
            }
        }
    }

    private var creationForm: some View {
        Section("故事设置") {
            TextField("用一句话描述故事", text: $theme)
            Menu("主题灵感", systemImage: "sparkles") {
                ForEach(prompts, id: \.self) { topic in Button(topic) { theme = topic; request = UUID() } }
            }
            Picker("语言", selection: $language) {
                Text("中文").tag("zh-Hans")
                Text("英文").tag("en")
            }
            Picker("页数", selection: $pageCount) {
                ForEach([6, 8, 12], id: \.self) { count in Text("\(count) 页").tag(count) }
            }
            TextField("虚构主角名字（选填）", text: $character)
            Toggle("我同意发送主题和虚构角色名用于绘本生成", isOn: $providerDisclosure)
            Text("配置了百炼的服务会使用云端模型生成文字和插图。请勿输入孩子的真实姓名或个人信息。")
                .font(.footnote).foregroundStyle(.secondary)
            if let allowance {
                Text(allowance.storiesUsed >= allowance.storyLimit
                     ? "绘本额度已用完。可在家长空间的「购买与恢复」解锁更多故事。"
                     : "绘本已用 \(allowance.storiesUsed) / \(allowance.storyLimit)")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("开始写故事") {
                run {
                    let result: ReadAlongStoryJob = try await send(Self.route, body: [
                        "theme": theme, "character": character, "language": language,
                        "pageCount": pageCount, "requestId": request.uuidString.lowercased(),
                    ])
                    select(result)
                    await loadAllowance()
                }
            }
            .disabled(!providerDisclosure || theme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || operation != nil
                      || allowance.map { $0.storiesUsed >= $0.storyLimit } == true)
        }
        .onChange(of: theme) { request = UUID() }
        .onChange(of: character) { request = UUID() }
        .onChange(of: language) { request = UUID() }
        .onChange(of: pageCount) { request = UUID() }
    }

    @ViewBuilder private func workflow(_ story: ReadAlongStoryJob) -> some View {
        Section {
            LabeledContent(story.title ?? story.brief.theme, value: status(story.state))
            if story.state == "queued_art" || story.state == "drawing" {
                ProgressView(value: Double(story.art.count), total: Double(story.brief.pageCount))
            }
            if let error = story.error { Text(errorText(error)).foregroundStyle(.red) }
        }
        if story.state == "review_text" || story.state == "review_art" {
            Section("审核文字") {
                ForEach(edited.indices, id: \.self) { index in
                    TextField("第 \(index + 1) 页", text: $edited[index], axis: .vertical)
                        .accessibilityLabel("编辑第 \(index + 1) 页")
                }
                if story.state == "review_text" || edited != story.pages {
                    Button("保存文字并生成插图") {
                        run {
                            _ = try await update(story, "edit", ["pages": edited])
                            select(try await update(story, "illustrate"))
                        }
                    }.disabled(operation != nil)
                }
            }
        }
        if story.state == "review_art" && edited == story.pages {
            Section("逐页审核插图") {
                ForEach(story.art, id: \.self) { page in
                    ReadAlongIllustrationPreview(path: path(story) + "/art/\(page)", number: page)
                    Button("重绘第 \(page) 页") { run { select(try await update(story, "redraw/\(page)")) } }
                        .disabled(operation != nil)
                }
            }
            Section("选择旁白") {
                Picker("声音", selection: $narrator) {
                    Text("设备朗读").tag("")
                    ForEach(client.activeVoices) { voice in Text(voice.label).tag(voice.voiceRevisionId) }
                }
                Button("确认绘本并保存") {
                    run {
                        var body: [String: Any] = ["confirm": true]
                        if !narrator.isEmpty { body["voiceRevisionId"] = narrator }
                        let next = try await update(story, "publish", body)
                        select(next)
                        if next.state == "ready" { try await save(next) }
                    }
                }.disabled(operation != nil)
            }
        }
        if story.state == "failed" {
            Button("从失败步骤重试") { run { select(try await update(story, "retry")) } }.disabled(operation != nil)
        }
        if (story.state == "audio" || story.state == "audio_failed"), let audio = story.audioJobId {
            VoiceJobView(jobID: audio) { _ in }
        }
        if story.state == "audio_failed" {
            Button("改用设备朗读并保存") {
                run {
                    let next = try await update(story, "publish")
                    select(next)
                    try await save(next)
                }
            }.disabled(operation != nil)
        }
        if story.state == "ready" {
            if savedVersion == story.versionId {
                Label("已保存到我的书架", systemImage: "checkmark.circle")
            } else {
                Button("保存到我的书架") { run { try await save(story) } }.disabled(operation != nil)
            }
        }
        Button("返回我的创作") {
            job = nil
            request = UUID()
            run { await loadJobs() }
        }.disabled(operation != nil)
    }

    private func path(_ story: ReadAlongStoryJob) -> String { Self.route + "/" + story.id }

    private func update(_ story: ReadAlongStoryJob, _ action: String, _ body: [String: Any] = [:]) async throws -> ReadAlongStoryJob {
        try await send(path(story) + "/" + action, body: body)
    }

    private func send(_ path: String, body: [String: Any]) async throws -> ReadAlongStoryJob {
        let response = try await client.object(path, "POST", body)
        let data = try JSONSerialization.data(withJSONObject: response)
        return try JSONDecoder().decode(ReadAlongStoryJob.self, from: data)
    }

    private func loadAllowance() async {
        allowance = try? await client.decode(ReadAlongAllowance.self, "/read-along/entitlements")
    }

    private func loadJobs() async {
        struct ListResult: Decodable { let items: [ReadAlongStoryJob] }
        do { jobs = try await client.decode(ListResult.self, Self.route).items }
        catch is CancellationError {}
        catch { problem = error.localizedDescription }
    }

    private func poll(_ identifier: String) async {
        do {
            while job?.id == identifier {
                try await Task.sleep(for: .seconds(2))
                let latest = try await client.decode(ReadAlongStoryJob.self, Self.route + "/" + identifier)
                guard job?.id == identifier else { return }
                if latest.running { job = latest; continue }
                select(latest)
                return
            }
        } catch is CancellationError {}
        catch { problem = error.localizedDescription }
    }

    private func select(_ selection: ReadAlongStoryJob) {
        job = selection
        edited = selection.pages
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        problem = nil
        operation = Task {
            defer { operation = nil }
            do { try await action() }
            catch is CancellationError {}
            catch { problem = error.localizedDescription }
        }
    }

    private func save(_ story: ReadAlongStoryJob) async throws {
        guard story.state == "ready", let profile = store.family?.profileID, let book = story.bookId,
              let version = story.versionId, let hash = story.contentHash, let title = story.title,
              story.art == Array(1...story.brief.pageCount) else { throw LibraryError.invalidBook }
        if savedVersion == version { return }
        let generation = client.generation
        let scope = StoryIllustrationStore.Scope(profile: profile, book: book, version: version)
        for page in story.art {
            let image = try await ReadAlongIllustrationPreview.fetch(path(story) + "/art/\(page)")
            try StoryIllustrationStore.saveReadAlong(image, page: page, in: scope)
        }
        try Task.checkCancellation()
        guard client.generation == generation, store.family?.profileID == profile else { throw CancellationError() }
        let locale = story.brief.language == "en" ? "en-US" : "zh-CN"
        if story.editionId == nil {
            do {
                try await ReadAlongDeviceAudio().prepare(book: book, revision: version, profile: profile,
                                                        locale: locale, pages: story.pages)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problem = "暂时无法缓存设备旁白。已安装本书语言的朗读声音时，仍可在共读页使用设备朗读。"
            }
        }
        try Task.checkCancellation()
        guard client.generation == generation, store.family?.profileID == profile else { throw CancellationError() }
        try store.publishApproved(bookID: book, versionID: version, title: title, language: locale,
                                  minAgeMonths: 24, maxAgeMonths: 71, pages: story.pages)
        client.bindReadAlongVersion(book: book, version: version, contentHash: hash)
        savedVersion = version
        if let edition = story.editionId {
            let local = VoiceBook(id: book, versionID: version, title: title, locale: locale, ageMonths: 24,
                                  pages: story.pages, isTemplate: false)
            do {
                let versions = try await client.narrations(for: local)
                if let selected = versions.first(where: { $0.editionId == edition }) {
                    try await client.prepareCachedEdition(selected, for: local)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problem = "绘本已保存。家庭旁白暂未缓存，可以用设备朗读。"
            }
        }
    }

    private func status(_ state: String) -> String {
        switch state {
        case "queued_text", "writing": "正在写故事"
        case "review_text": "等待审核文字"
        case "queued_art", "drawing": "正在画插图"
        case "review_art": "等待审核插图"
        case "audio": "正在合成声音"
        case "audio_failed": "合成暂未完成"
        case "ready": "生成完成"
        default: "生成暂未完成"
        }
    }

    private func errorText(_ error: String) -> String {
        switch error {
        case "content_safety_rejected", "content_exceeds_age_band":
            "故事未通过内容或适龄检查，无法进入儿童书架。"
        case "story_provider_mode_changed":
            "声音伴读服务配置已更新，请返回并重新提交。"
        default:
            "这个步骤暂未完成。可在现有进度上重试。"
        }
    }
}

@MainActor
private struct ReadAlongIllustrationPreview: View {
    let path: String
    let number: Int
    @State private var image: UIImage?
    @State private var error = false
    @State private var retry = 0

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("第 \(number) 页插图") }
            else if error { Button("重试加载第 \(number) 页插图") { retry += 1 } }
            else { ProgressView("加载插图") }
        }
        .task(id: retry) {
            error = false
            do { image = UIImage(data: try await Self.fetch(path)) }
            catch is CancellationError {}
            catch { self.error = true }
        }
    }

    static func fetch(_ path: String) async throws -> Data {
        struct Payload: Decodable { let image: String }
        let payload = try await FamilyVoiceClient.shared.decode(Payload.self, path)
        guard let data = Data(base64Encoded: payload.image), data.count <= 2 * 1024 * 1024,
              UIImage(data: data) != nil else { throw VoiceFailure("插图无法读取。") }
        return data
    }
}
