import SwiftUI

struct StoryStudioView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var learning: LearningStore
    @ObservedObject private var voices = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @State private var workspace: StoryWorkspace?
    @State private var loadError: String?
    @State private var work: Task<Void, Never>?
    @State private var reviewVersion: UUID?

    var body: some View {
        Group {
            if let studio = workspace {
                Form {
                    Section {
                        Menu("打开其他草稿") {
                            ForEach(studio.drafts, id: \.bookID) { item in
                                Button(item.text?.title ?? (item.brief.theme.isEmpty ? "未命名草稿" : item.brief.theme)) {
                                    studio.open(item)
                                }
                            }
                        }
                        .disabled(studio.drafts.isEmpty || studio.running != nil)
                        Button("新建绘本") { studio.newDraft(age: store.ageMonths) }
                            .disabled(studio.running != nil)
                    }
                    brief(studio)
                    if !studio.draft.outline.isEmpty {
                        Section("故事大纲") {
                            TextField("每行一段情节", text: Binding(get: { studio.draft.outline }, set: { new in
                                studio.edit { $0.updateOutline(new) }
                            }), axis: .vertical)
                            Button("按大纲生成分页正文") { run(.pages, in: studio) }
                        }
                        .disabled(studio.running != nil)
                    }
                    if let text = studio.draft.text {
                        Section("家长审阅 · 第 \(studio.draft.revision) 版") {
                            TextField("书名", text: Binding(get: { studio.draft.text?.title ?? "" }, set: { title in
                                studio.edit { draft in
                                    guard var value = draft.text else { return }
                                    value.title = title
                                    draft.updateText(value)
                                }
                            }))
                            ForEach(text.pages.indices, id: \.self) { index in
                                VStack(alignment: .leading) {
                                    Text("第 \(index + 1) 页").font(.caption).foregroundStyle(.secondary)
                                    TextField("正文", text: pageBinding(index, studio), axis: .vertical)
                                }
                            }
                            if studio.draft.isApproved {
                                Label("已确认并加入家庭书架", systemImage: "checkmark.seal")
                                if let book = store.books.first(where: { $0.versionID == studio.draft.versionID }) {
                                    NavigationLink("查看绘本及生成旁白") { LibraryDetailView(store: store, book: book) }
                                }
                                Button("新建插画版本") { studio.edit { $0.startIllustratedRevision() } }
                            } else if studio.draft.hasPassedSafety {
                                Button("确认当前版本并加入书架") { reviewVersion = studio.draft.versionID }
                                    .disabled(!studio.draft.canPublishIllustrations)
                                if !studio.draft.canPublishIllustrations {
                                    Text("请先确认或移除尚未审核的 AI 场景。")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            } else {
                                Button("检查正文与适龄性") { run(.safety, in: studio) }
                            }
                        }
                        .disabled(studio.running != nil)
                        if studio.draft.hasPassedSafety, let scope = activeArtworkScope {
                            StoryArtworkEditor(studio: studio, scope: scope)
                                .id(scope)
                                .disabled(studio.running != nil)
                        }
                    }
                    if let stage = studio.running {
                        Section {
                            ProgressView(stage.label)
                            Button("暂停并保留草稿") { pause() }
                        }
                    } else if let step = studio.draft.pending {
                        Button("继续上次任务") { run(step, in: studio) }
                    }
                    if let message = studio.message {
                        Text(message).foregroundStyle(.red).accessibilityLabel("任务提示，\(message)")
                    }
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("草稿暂时无法打开", systemImage: "doc")
                } description: { Text(loadError) } actions: {
                    Button("重试") { load() }
                }
            } else {
                ProgressView("正在打开草稿")
            }
        }
        .navigationTitle("创作家庭绘本")
        .task { if workspace == nil { load() } }
        .onDisappear { pause() }
        .onChange(of: activeArtworkScope) { old, _ in
            if let old, let workspace, !workspace.drafts.contains(where: { $0.versionID == old.version }) {
                StoryIllustrationStore.removeUnpublishedRevision(in: old)
            }
        }
        .onChange(of: phase) { _, new in if new == .background { pause() } }
        .confirmationDialog("已读过每一页，确认孩子可以阅读此版本？", isPresented: Binding(
            get: { reviewVersion != nil }, set: { if !$0 { reviewVersion = nil } }
        ), titleVisibility: .visible, presenting: reviewVersion) { version in
            Button("确认加入书架") { publish(version) }
            Button("继续审阅", role: .cancel) {}
        }
    }

    private var activeArtworkScope: StoryIllustrationStore.Scope? {
        guard let profile = store.family?.profileID, let draft = workspace?.draft else { return nil }
        return StoryIllustrationStore.Scope(profile: profile, book: draft.bookID, version: draft.versionID)
    }

    private func brief(_ studio: StoryWorkspace) -> some View {
        Section("本篇创作设置") {
            TextField("故事主题，例如小兔观察雨滴", text: setting(\.theme, studio), axis: .vertical)
            Picker("适读月龄", selection: setting(\.age, studio)) {
                Text("请选择").tag(nil as StoryAgeBand?)
                ForEach(StoryAgeBand.allCases) { Text($0.label).tag(Optional($0)) }
            }
            Picker("语言", selection: setting(\.language, studio)) {
                ForEach(StoryLanguage.allCases) { Text($0.label).tag($0) }
            }
            Picker("篇幅", selection: setting(\.length, studio)) {
                ForEach(StoryLength.allCases) { Text($0.label).tag($0) }
            }
            Picker("主角", selection: setting(\.character, studio)) {
                ForEach(StoryCharacter.allCases) { Text($0.label).tag($0) }
            }
            Picker("今日学习内容", selection: Binding(
                get: { studio.draft.brief.learningFocus?.id },
                set: { id in
                    studio.edit { draft in
                        var brief = draft.brief
                        brief.learningFocus = learning.storyLearningFocuses.first { $0.id == id }
                        draft.updateBrief(brief)
                    }
                }
            )) {
                Text("不加入").tag(nil as String?)
                ForEach(learning.storyLearningFocuses) { focus in
                    Text(focus.title).tag(Optional(focus.id))
                }
                if let saved = studio.draft.brief.learningFocus,
                   !learning.storyLearningFocuses.contains(where: { $0.id == saved.id }) {
                    Text(saved.title + "（草稿已保留）").tag(Optional(saved.id))
                }
            }
            if learning.storyLearningFocuses.isEmpty, studio.draft.brief.learningFocus == nil {
                Text("在今日学习里安排一项活动，或读一篇分级故事，即可带入英语词句。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Picker("旁白偏好", selection: Binding(get: { studio.draft.preferredVoiceID }, set: { value in
                studio.edit { $0.preferredVoiceID = value }
            })) {
                Text("稍后选择").tag(nil as String?)
                ForEach(voices.activeVoices) { voice in
                    Text(voice.label).tag(Optional(voice.voiceRevisionId))
                }
                if let saved = studio.draft.preferredVoiceID, !voices.activeVoices.contains(where: { $0.voiceRevisionId == saved }) {
                    Text("曾选择的声音（当前不可用）").tag(Optional(saved))
                }
            }
            .disabled(studio.draft.isApproved)
            Text("请使用虚构角色，避免填写真实姓名和联系方式。修改创作设置后会重新生成大纲和正文。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("生成故事大纲") { run(.outline, in: studio) }
        }
        .disabled(studio.running != nil)
    }

    private func setting<Value>(_ key: WritableKeyPath<StoryBrief, Value>, _ studio: StoryWorkspace) -> Binding<Value> {
        Binding(get: { studio.draft.brief[keyPath: key] }, set: { value in
            studio.edit { draft in
                var brief = draft.brief
                brief[keyPath: key] = value
                draft.updateBrief(brief)
            }
        })
    }

    private func pageBinding(_ index: Int, _ studio: StoryWorkspace) -> Binding<String> {
        Binding(get: {
            guard let text = studio.draft.text, text.pages.indices.contains(index) else { return "" }
            return text.pages[index]
        }, set: { value in
            studio.edit { draft in
                guard var text = draft.text, text.pages.indices.contains(index) else { return }
                text.pages[index] = value
                draft.updateText(text)
            }
        })
    }

    private func load() {
        do {
            guard let profile = store.family?.profileID else { throw LibraryError.unavailable }
            let provider = OnDeviceStoryProvider()
            workspace = try StoryWorkspace(repository: StoryDraftStorage(profileID: profile),
                                           provider: provider, safety: provider, age: store.ageMonths)
            loadError = nil
        } catch {
            loadError = "请检查本机存储空间后重试。"
        }
    }

    private func run(_ step: StoryOperation, in studio: StoryWorkspace) {
        guard studio.running == nil else { return }
        work?.cancel()
        work = Task { await studio.run(step) }
    }

    private func pause() {
        work?.cancel()
        work = nil
        workspace?.pause()
    }

    private func publish(_ version: UUID) {
        workspace?.approve(version: version) { draft in
            guard let text = draft.text, let age = draft.brief.age, let profile = store.family?.profileID else {
                throw StoryIssue.reviewRequired
            }
            try StoryIllustrationStore.publish(draft, profile: profile) {
                try store.publishApproved(bookID: draft.bookID, versionID: version, title: text.title,
                    language: draft.brief.language.rawValue, minAgeMonths: age.minimum, maxAgeMonths: age.maximum,
                    pages: text.pages, preferredVoiceID: draft.preferredVoiceID)
            }
        }
        reviewVersion = nil
    }
}
