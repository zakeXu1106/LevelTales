import Combine
import AVFoundation
import os
import SwiftUI
import UIKit
import PhotosUI

private struct ReadAlongArchiveEntry: Decodable, Identifiable {
    let id: String
    let bookId: UUID
    let versionId: UUID
    let reviewKey: String
    let title: String
    let language: String
    let pageCount: Int
}

struct ReadAlongStoryJob: Decodable, Identifiable {
    struct EditorialReview: Decodable, Sendable {
        let mode: String
        let revisedPages: [Int]
    }

    struct Brief: Decodable, Sendable {
        let editorReview: EditorialReview?
        let portrait: Int?
        let portraitID: String?
        let layers: [String]?
        let referenceVersion: Int?
        var snapshot: CottageWardrobe? {
            guard portraitID == nil, (referenceVersion == 3 || referenceVersion == 4 || referenceVersion == 5), let portrait, let layers else { return nil }
            return CottageWardrobe.snapshot(portrait: portrait, layers: layers)
        }
        let theme: String
        let language: String
        let pageCount: Int
        let ageBand: String?
        let seriesId: UUID?
        let episodeNo: Int?
        let moonEdition: Bool?
        let voiceRevisionId: String?
        let title: String?
        let twistStyle: String?
        let refrain: String?
        let interactionCues: [String]?
    }

    struct SegmentProgress: Decodable {
        let completed: Int
        let total: Int
    }

    struct SegmentClip: Decodable, Identifiable {
        let id: String
        let page: Int
        let segment: Int
        let voiceRevisionId: String
    }

    let id: String
    let state: String
    let title: String?
    let brief: Brief
    let scene: StoryScene?
    let emotion: String?
    let pages: [String]
    let art: [Int]
    let reviewNotes: [String: String]?
    let aiReviewed: Bool?
    let reviewKey: String?
    let candidatePage: Int?
    let error: String?
    let bookId: UUID?
    let versionId: UUID?
    let contentHash: String?
    let editionId: String?
    let laterEditionId: String?
    let artDigests: [String]?
    let audioJobId: String?
    let systemNarration: Bool?
    let restartsRemaining: Int?
    let canRedraw: Bool?
    let redrawsRemaining: Int?
    let segmentProgress: SegmentProgress?
    let segmentClips: [SegmentClip]?
    let interactionCues: [String]?
    let refrain: String?

    var running: Bool { ["queued_text", "writing", "queued_art", "drawing", "preparing_audio", "audio"].contains(state) }

    var resolvedRefrain: String? {
        for candidate in [refrain, brief.refrain] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    var resolvedInteractionCues: [String]? {
        for candidate in [interactionCues, brief.interactionCues] {
            if let list = candidate,
               list.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return list
            }
        }
        return nil
    }
}

struct ReadAlongOutline: Decodable, Identifiable, Sendable {
    let id: String
    let brief: ReadAlongStoryJob.Brief
    let pages: [String]
    let edited: [Bool]
    let state: String
    let error: String?
    let storyId: String?
    let history: [[String]]?
    let title: String?
    let twistStyle: String?
    let parentHook: String?
    let refrain: String?

    var running: Bool { ["queued", "running"].contains(state) }

    var displayTitle: String {
        for candidate in [title, brief.title] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return brief.theme
    }

    var resolvedTwistStyle: String? {
        for candidate in [twistStyle, brief.twistStyle] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }
}

private struct ReadAlongSegmentJob: Decodable {
    let id: String
    let state: String
}

enum ReadAlongPollBackoff: Sendable {
    static let maxConsecutiveFailures = 5

    nonisolated static func delaySeconds(
        forFailureCount failures: Int,
        baseSeconds: Int = 3,
        maxSeconds: Int = 30,
        maxAttempts: Int = maxConsecutiveFailures
    ) -> Int? {
        guard failures >= 1, failures <= maxAttempts, baseSeconds > 0, maxSeconds >= baseSeconds else {
            return nil
        }
        let shift = min(failures - 1, 10)
        let scaled = baseSeconds * (1 << shift)
        return min(maxSeconds, scaled)
    }
}

@MainActor
struct ReadAlongStudioView: View {
    @ObservedObject var store: LibraryStore
    var libraryFirst = false
    var suggestedTopic: String? = nil
    var moonProject = false
    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @State private var theme = ""
    @State private var idea = 0
    @State private var character = ""
    @State private var language = "zh-Hans"
    @State private var pageCount = FamilyLength.suggested(months: nil)
    @State private var interests = [String]()
    @State private var providerDisclosure = false
    @State private var removing: ReadAlongArchiveEntry?
    @State private var restoreStatus: String?
    @State private var archiveCursor: Int? = 0
    @State private var archive: [ReadAlongArchiveEntry] = []
    @State private var loadedArt = Set<String>()
    @State private var previousStory = ""
    @State private var jobs: [ReadAlongStoryJob] = []
    @State private var job: ReadAlongStoryJob?
    @State private var plan: ReadAlongOutline?
    @State private var plans = [ReadAlongOutline]()
    @State private var outlinePages = [String]()
    @State private var editingPage: Int?
    @State private var edited = [String]()
    @State private var narrator = ""
    @State private var narrationScene = StoryScene.anytime
    @State private var segmentJob: ReadAlongSegmentJob?
    @State private var segmentTarget: String?
    @State private var segmentPlayer: AVAudioPlayer?
    @State private var problem: String?
    @State private var pollNotice: String?
    @State private var pollNonce = UUID()
    @State private var showAllReviewPages = false
    @State private var inspectedReviewPage: Int?
    @State private var request = UUID()
    @State private var operation: Task<Void, Never>?
    @State private var restartRequest = UUID()
    @State private var savedVersion: UUID?
    @State private var allowance: ReadAlongAllowance?
    @State private var storyLook = CottageWardrobe()
    @State private var portraitID: String?
    @State private var twistStyle: String?
    private static let route = "/read-along/stories"
    private static let planRoute = "/read-along/plans"

    var body: some View {
        #if DEBUG
        if ProductScope.current.localPreview && !moonProject {
            PreviewStoryStudio(store: store, suggestedTopic: suggestedTopic)
        } else {
            serviceView
        }
        #else
        serviceView
        #endif
    }

    private func syncProfilePreferences() {
        guard let profile = store.family?.profileID else { return }
        let prefs = ReadAlongLocalPreferences(profile: profile)
        interests = prefs.storyInterests
        storyLook = prefs.outfit
        if moonProject {
            portraitID = nil
            interests = []
            character = prefs.preferences.string(forKey: prefs.activityKey + ".moonName")
                ?? prefs.preferences.string(forKey: prefs.activityKey + ".personalName") ?? ""
            return
        }
        portraitID = prefs.preferences.string(forKey: prefs.activityKey + ".cartoon")
        character = prefs.preferences.string(forKey: prefs.activityKey + ".heroName") ?? ""
    }

    private var serviceView: some View {
        studioLifecycle
        .storyFormStyle()
        .navigationTitle(plan != nil ? "故事预览" : (libraryFirst ? "我的作品与进度" : "宝贝当主角"))
        .task(id: outlineTaskID) { await monitorOutline() }
        .privacySensitive()
        .onAppear { syncProfilePreferences() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)) { _ in
            syncProfilePreferences()
        }
        .task(id: "\(client.generation)-\(client.isParentSession)-\(store.family?.profileID.uuidString ?? "guest")") {
            guard client.isParentSession else { return }
            pageCount = FamilyLength.suggested(months: store.ageMonths)
            syncProfilePreferences()
            if theme.isEmpty {
                language = ReadAlongLanguageRange.initialValue() == .english ? "en" : "zh-Hans"
            }
            if theme.isEmpty, let suggestedTopic, FamilyScenario.all.contains(where: { $0.id == suggestedTopic }) { theme = suggestedTopic }
            if moonProject { pageCount = 10; language = "zh-Hans"; theme = "trip" }
            if libraryFirst && archiveCursor == 0 {
                do { try await loadArchive(0) }
                catch is CancellationError { return }
                catch { problem = error.localizedDescription }
            }
            try? await client.refresh()
            let prefs = NarratorSettings.load(owner: client.narrationCacheScope)
            if narrator.isEmpty, prefs.preferFamily, (language != "en" || prefs.englishFamily), client.activeVoices.count == 1 {
                narrator = client.activeVoices.first?.voiceRevisionId ?? ""
            }
            await loadJobs()
            await loadPlans()
            await loadAllowance()
        }
        .task(id: segmentJob?.id) {
            guard let current = segmentJob else { return }
            await watchSegment(current)
        }
        .task(id: "\(job?.id ?? "")|\(job?.state ?? "")|\(pollNonce.uuidString)") {
            if let job, job.running { await poll(job.id) }
            if let job, job.state == "ready", job.versionId != savedVersion, operation == nil {
                run { try await save(job) }
            }
        }
    }

    private var outlineTaskID: String { (plan?.id ?? "") + "|" + (plan?.state ?? "") }

    private var studioLifecycle: some View {
        studioContent
        .onDisappear { operation?.cancel(); operation = nil; stopSegmentPreview() }
        .onChange(of: phase) { if phase != .active { stopSegmentPreview() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { _ in
            stopSegmentPreview()
        }
        .onChange(of: client.generation) {
            operation?.cancel()
            operation = nil
            stopSegmentPreview()
            segmentJob = nil
            segmentTarget = nil
            narrator = ""
            job = nil
            previousStory = ""
            jobs = []
            removing = nil
            restoreStatus = nil
            archive = []
            archiveCursor = 0
            loadedArt = []
            plan = nil
            plans = []
            outlinePages = []
            savedVersion = nil
            allowance = nil
            edited = []
            theme = ""
            portraitID = nil
            twistStyle = nil
            character = ""
            interests = []
            storyLook = CottageWardrobe()
            request = UUID()
            providerDisclosure = false
            problem = nil
            pollNotice = nil
            showAllReviewPages = false
            inspectedReviewPage = nil
        }
    }

    private var studioContent: some View {
        Group {
            if let plan, client.isParentSession {
                outlineScreen(plan)
            } else {
                studioForm
            }
        }
    }

    private func monitorOutline() async {
        guard let plan, plan.running else { return }
        do {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(1))
                let updated = try await client.decode(ReadAlongOutline.self, Self.planRoute + "/" + plan.id)
                if updated.state != plan.state { showOutline(updated); return }
            }
        } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    private var studioForm: some View {
        Form {
            if !libraryFirst && job == nil {
                StoryFeatureHeader(action: .create, title: "今天，宝贝遇到了什么？",
                                   detail: "选好主题和主角，先看看故事大纲。")
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            if !client.connected || !client.isParentSession {
                NavigationLink("连接已核验的家庭账号") { FamilyVoiceView(requireService: moonProject) }
            } else if let job {
                workflow(job)
            } else {
                if libraryFirst {
                    cloudLibrary
                    if let profile = store.family?.profileID { profileSettings(profile) }
                } else { creationForm }
                if !plans.isEmpty {
                    Section("已有大纲") {
                        ForEach(plans) { entry in
                            Button {
                                showOutline(entry)
                            } label: {
                                let hero = outlineHeroName(entry)
                                let mismatch = portraitID == nil && (entry.brief.portraitID != nil || (entry.brief.portrait != nil && entry.brief.portrait != storyLook.portrait))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.state == "discarded" ? "\(entry.displayTitle)（已归档）" : entry.displayTitle)
                                    if let hero {
                                        Text(mismatch ? "原主角：\(hero)（与当前小屋主角不同）" : "主角：\(hero)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                if !libraryFirst { cloudLibrary }
                if !jobs.isEmpty {
                    Section("我的创作") {
                        ForEach(jobs) { previous in
                            Button {
                                run { select(try await client.decode(ReadAlongStoryJob.self, path(previous))) }
                            } label: {
                                LabeledContent(previous.title ?? previous.brief.theme, value: status(previous.state))
                            }
                        }
                    }
                }
            }
            if let restoreStatus { ProgressView(restoreStatus) }
            else if operation != nil { ProgressView() }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
    }

    private func outlineHeroName(_ entry: ReadAlongOutline) -> String? {
        if let look = entry.brief.snapshot { return CottageWardrobe.names[look.portrait] }
        if entry.brief.portraitID != nil { return "专属卡通主角" }
        if let p = entry.brief.portrait, CottageWardrobe.names.indices.contains(p) {
            return CottageWardrobe.names[p]
        }
        return nil
    }

    private struct TwistBranch: Identifiable {
        let id: String
        let label: String
    }

    private static let twistBranches: [TwistBranch] = [
        TwistBranch(id: "companion_oops", label: "🎭 让伙伴出个滑稽乌龙"),
        TwistBranch(id: "kid_boss", label: "🚦 让宝贝反过来当指挥")
    ]

    private func outlineScreen(_ entry: ReadAlongOutline) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(entry.displayTitle).font(.title2.bold())
                StoryHookHighlightCard(parentHook: entry.parentHook, refrain: entry.refrain)
                if entry.brief.moonEdition == true {
                    Text("\(entry.brief.pageCount) 页定稿 · 使用 \(FamilyLength.units(entry.brief.pageCount)) 个名额。先审首图，再制作其余插画。制作完成后整本确认一次。")
                }
                if let look = entry.brief.snapshot {
                    Label("锁定主角与伙伴：" + look.storyCastDescription + (entry.brief.moonEdition == true ? "（沿用本次穿搭）" : "（服装随故事场景自然搭配）"), systemImage: "lock.fill").font(.footnote)
                    if portraitID == nil && look.portrait != storyLook.portrait {
                        Text("这份大纲创建时锁定了「\(CottageWardrobe.names[look.portrait])」，不会改动故事小屋当前的「\(CottageWardrobe.names[storyLook.portrait])」。如需用当前主角，请返回重新查看大纲。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if entry.state == "draft" && entry.brief.moonEdition != true {
                    Text("大纲免费，可逐页编辑。首图满意后继续制作，每本可主动重绘 2 次。上架使用 \(FamilyLength.units(entry.brief.pageCount)) 个名额，失败释放。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if entry.state == "draft" && entry.brief.moonEdition != true {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("给故事加一点反转（可选）")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        let activeStyle = twistStyle ?? entry.resolvedTwistStyle
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Self.twistBranches) { branch in
                                    let selected = activeStyle == branch.id
                                    Button {
                                        let next = selected ? nil : branch.id
                                        twistStyle = next
                                        run {
                                            showOutline(try await sendPlan("/" + entry.id + "/regenerate", [
                                                "pages": outlinePages,
                                                "twistStyle": next ?? ""
                                            ]))
                                        }
                                    } label: {
                                        Text(branch.label)
                                            .font(.subheadline.weight(.semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .foregroundStyle(selected ? Color.white : SproutTheme.day.ink)
                                            .background(selected ? SproutTheme.day.accent : SproutTheme.day.secondarySurface, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(operation != nil)
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                }
                            }
                        }
                    }
                    Button("换一个故事创意 · 免费") {
                        let style = twistStyle ?? entry.resolvedTwistStyle ?? ""
                        run {
                            showOutline(try await sendPlan("/" + entry.id + "/regenerate", [
                                "pages": outlinePages,
                                "twistStyle": style
                            ]))
                        }
                    }.disabled(operation != nil)
                }
                if !entry.running, let history = entry.history, !history.isEmpty {
                    Menu("之前的大纲 · 最近五版") {
                        ForEach(history.indices, id: \.self) { slot in
                            Button("第 \(slot+1) 版前 · " + (history[slot].first ?? "")) {
                                outlinePages = history[slot]
                            }
                        }
                    }.disabled(entry.state != "draft")
                }
                if entry.running { ProgressView("正在准备每页情节") }
                if entry.state == "draft" && entry.error != nil { Text("新创意暂时没准备好，已找回上一版。") }
                if entry.state == "failed" {
                    Text(errorText(entry.error ?? "")).foregroundStyle(.secondary)
                    Button("重试大纲") { run { showOutline(try await sendPlan("/" + entry.id + "/retry")) } }
                }
                if !outlinePages.isEmpty {
                    StoryOutlineSummary(pages: outlinePages)
                    DisclosureGroup("查看与编辑完整大纲") {
                        ForEach(outlinePages.indices, id: \.self) { index in
                            outlineCard(entry, index: index)
                        }
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
                if entry.state == "draft" && entry.brief.moonEdition != true {
                    Button("归档并返回参数") {
                        run {
                            _ = try await sendPlan("/" + entry.id + "/archive", ["pages": outlinePages])
                            closeOutline()
                            await loadPlans()
                        }
                    }
                }
                if entry.state == "discarded" {
                    Button("恢复大纲") { run { showOutline(try await sendPlan("/" + entry.id + "/restore")) } }
                }
                Button("返回我的创作") { closeOutline(); run { await loadPlans() } }
            }.padding(20)
        }
        .safeAreaInset(edge: .bottom) { outlineConfirmation(entry) }
        .task { await loadAllowance() }
    }

    private func outlineCard(_ entry: ReadAlongOutline, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("第 \(index + 1) 页").font(.headline)
                if outlinePages[index] != entry.pages[index] ||
                    (entry.edited.indices.contains(index) && entry.edited[index]) {
                    Text("已编辑").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if entry.state == "draft" && entry.brief.moonEdition != true {
                    Button(editingPage == index ? "完成编辑" : "编辑") {
                        editingPage = editingPage == index ? nil : index
                    }.font(.subheadline)
                }
            }
            if editingPage == index {
                TextField("一句话情节", text: $outlinePages[index], axis: .vertical)
                    .accessibilityLabel("第 \(index + 1) 页情节")
            } else {
                Text(outlinePages[index])
            }
        }
        .padding(14).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private func outlineConfirmation(_ entry: ReadAlongOutline) -> some View {
        if entry.state == "draft" || entry.state == "confirmed" {
            let units = FamilyLength.units(entry.brief.pageCount)
            let hasRoom = (allowance?.availableStories ?? 0) >= units
            let extra = max(0, units - (allowance?.availableStories ?? 0) + (allowance?.packRemaining ?? 0))
            let hint = extra > 0 ? "（含加购 \(extra) 个）" : ""
            let title = entry.state == "confirmed" ? "打开生成进度" : (hasRoom ? "先画首图 · 暂占 \(units) 个名额" + hint : "需 \(units) 个名额 · 请检查家庭额度")
            Button(title) {
                run {
                    do { try await confirmOutline(entry) }
                    catch { await loadAllowance(); throw error }
                }
            }
            .disabled((!hasRoom && entry.state == "draft") || operation != nil || outlinePages.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
            .padding(18).background(.regularMaterial)
        }
    }

    private func confirmOutline(_ entry: ReadAlongOutline) async throws {
        let confirmed: ReadAlongOutline
        if entry.state == "confirmed" {
            confirmed = entry
        } else {
            confirmed = try await sendPlan("/" + entry.id + "/confirm", ["pages": outlinePages, "usePack": (allowance?.packRemaining ?? 0) > 0 && (allowance?.availableStories ?? 0) - (allowance?.packRemaining ?? 0) < FamilyLength.units(entry.brief.pageCount)])
        }
        guard let story = confirmed.storyId else { throw LibraryError.invalidBook }
        showOutline(confirmed)
        let progress = try await client.decode(ReadAlongStoryJob.self, Self.route + "/" + story)
        closeOutline()
        select(progress)
        await loadAllowance()
    }

    private func showOutline(_ entry: ReadAlongOutline) {
        plan = entry
        outlinePages = entry.pages
        editingPage = nil
        twistStyle = entry.resolvedTwistStyle
    }

    private func closeOutline() {
        plan = nil
        outlinePages = []
        twistStyle = nil
        request = UUID()
    }

    private func sendPlan(_ path: String, _ body: [String: Any] = [:]) async throws -> ReadAlongOutline {
        let response = try await client.object(Self.planRoute + path, "POST", body)
        return try JSONDecoder().decode(ReadAlongOutline.self, from: JSONSerialization.data(withJSONObject: response))
    }

    private func loadPlans() async {
        struct Response: Decodable { let items: [ReadAlongOutline] }
        do { plans = try await client.decode(Response.self, Self.planRoute).items }
        catch is CancellationError {}
        catch { problem = error.localizedDescription }
    }

    private var cloudLibrary: some View {
        Section("云端作品 · 恢复到本机") {
            ForEach(archive) { item in
                Button {
                    run {
                        let latest = try await client.decode(ReadAlongStoryJob.self, Self.route + "/" + item.id)
                        guard latest.versionId == item.versionId, latest.reviewKey == item.reviewKey else {
                            throw LibraryError.immutableVersion
                        }
                        select(latest)
                        try await save(latest, recheck: true)
                    }
                } label: {
                    HStack(spacing: 12) {
                        ReadAlongArchiveCover(path: Self.route + "/" + item.id + "/art/1")
                        VStack(alignment: .leading) {
                            Text(item.title).font(.headline)
                            Text("\(item.language == "en" ? "英文" : "中文") · \(item.pageCount) 页")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "icloud.and.arrow.down")
                    }
                }.disabled(operation != nil)
                Menu("管理《\(item.title)》") {
                    if let owner = client.narrationCacheScope,
                       store.books.contains(where: { $0.versionID == item.versionId && $0.cloudOwner == owner }) {
                        Button("移除本机下载 · 可恢复") {
                            run {
                                try store.removeDownload(item.versionId, owner: owner)
                                savedVersion = nil
                            }
                        }
                    }
                    Button("从云端删除作品", role: .destructive) { removing = item }
                }.disabled(operation != nil)
            }
            if let cursor = archiveCursor {
                Button(cursor == 0 ? "查看可恢复的作品" : "加载更早的作品") {
                    run { try await loadArchive(cursor) }
                }.disabled(operation != nil)
            } else if archive.isEmpty {
                Text("当前账号还没有已完成的作品。")
            }
            Text("恢复已有作品免扣额度。家庭旁白需要重新验证授权。").font(.footnote)
        }
        .confirmationDialog("永久删除云端作品？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing
        ) { item in
            Button("永久删除", role: .destructive) {
                run { try await removeCloudWork(item) }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("《\(item.title)》的图文和配音将无法恢复，已用额度不退。其他设备下次联网同步后移除。")
        }
    }

    private func removeCloudWork(_ item: ReadAlongArchiveEntry) async throws {
        guard let owner = client.narrationCacheScope else { throw LibraryError.invalidBook }
        let version = item.versionId
        let response = try await client.object(Self.route + "/" + item.id + "/remove", "POST",
                                               ["confirm": true, "reviewKey": item.reviewKey])
        guard response["removed"] as? Bool == true, client.narrationCacheScope == owner else { throw CancellationError() }
        archive.removeAll { $0.id == item.id }
        jobs.removeAll { $0.id == item.id }
        savedVersion = nil
        try store.removeDownload(version, owner: owner)
        await loadPlans()
    }

    private func loadArchive(_ cursor: Int) async throws {
        struct Page: Decodable { let items: [ReadAlongArchiveEntry]; let next: Int? }
        let generation = client.generation
        let result = try await client.decode(Page.self, "/read-along/archive/summary/" + String(cursor))
        try Task.checkCancellation()
        guard generation == client.generation else { throw CancellationError() }
        let known = Set(archive.map(\.id))
        archive.append(contentsOf: result.items.filter { !known.contains($0.id) })
        archiveCursor = result.next
    }

    private var ageBand: String {
        ReadAlongHomePresentation.ageBand(months: store.ageMonths)
    }

    @ViewBuilder private var seriesPicker: some View {
        let ready = jobs.filter { $0.state == "ready" && $0.bookId != nil }
        if !ready.isEmpty {
            Picker("接着哪本讲", selection: $previousStory) {
                Text("独立故事").tag("")
                ForEach(ready) { item in
                    Text((item.title ?? item.brief.theme) + " · 第 " + String(item.brief.episodeNo ?? 1) + " 集").tag(item.id)
                }
            }.onChange(of: previousStory) { request = UUID() }
            if !previousStory.isEmpty {
                Text("延续上本的结尾，主角形象沿用当前档案。续集按新书计名额。").font(.footnote)
            }
        }
    }

    private func profileSettings(_ profile: UUID) -> some View {
        let prefs = ReadAlongLocalPreferences(profile: profile)
        return Section("家庭创作档案") {
            TextField("虚构主角名字（选填）", text: Binding(get: { character }, set: { name in
                guard client.isParentSession, store.family?.profileID == profile else { return }
                character = name
                prefs.preferences.set(name, forKey: prefs.activityKey + ".heroName")
            }))
            FamilyPortraitEditor(client: client, selected: Binding(get: { portraitID }, set: { id in
                guard client.isParentSession, store.family?.profileID == profile else { return }
                portraitID = id
                prefs.preferences.set(id, forKey: prefs.activityKey + ".cartoon")
            }))
            Text("请勿填写真实姓名。名字和卡通形象沿用到下次云端创作。未选择专属卡通图时使用故事小屋的角色。").font(.footnote)
        }
    }

    private var finalLook: CottageWardrobe { storyLook.forStory(theme, automatic: false) }

    private var creationForm: some View {
        Section("选择故事主题") {
            if moonProject, let profile = store.family?.profileID {
                TextField("虚构小名（可选）", text: Binding(get: { character }, set: { name in
                    character = String(name.prefix(12))
                    let prefs = ReadAlongLocalPreferences(profile: profile)
                    prefs.preferences.set(character, forKey: prefs.activityKey + ".moonName")
                }))
            }
            if portraitID == nil {
                StoryProfileSummary(look: finalLook, interests: interests)
            } else {
                Text("沿用家庭创作档案中的专属卡通形象。").font(.footnote)
            }
            if moonProject {
                Text("爸爸把晚安藏在月亮里").font(.headline)
                Text("中文 · \(pageCount) 页 · \(FamilyLength.units(pageCount)) 个名额。故事中的回家时间为虚构情节。")
                NavigationLink("录制、试听或启用家人声音") { FamilyVoiceView(requireService: moonProject) }
                Picker("AI 故事声音", selection: $narrator) {
                    Text("请选择已授权声音").tag("")
                    ForEach(client.activeVoices) { voice in Text(voice.label).tag(voice.voiceRevisionId) }
                }
                Button("刷新声音列表") { run { try await client.refresh() } }
            } else {
            FamilyChoices(selection: $theme, english: language.hasPrefix("en"))
            StoryIdeaPicker(topic: theme, english: language.hasPrefix("en"), index: $idea)
                .onChange(of: idea) { request = UUID() }
            seriesPicker
            FamilyFormatPicker(pages: $pageCount, showDuration: true)
            Text("制作将使用 \(FamilyLength.units(pageCount)) 个名额，大纲免费。").font(.footnote)
            DisclosureGroup("更多设置 · \(language == "en" ? "英文" : "中文") · \(pageCount) 页") {
                Picker("语言", selection: $language) {
                    Text("中文").tag("zh-Hans")
                    Text("英文").tag("en")
                }
                .onChange(of: language) {
                    let prefs = NarratorSettings.load(owner: client.narrationCacheScope)
                    if language == "en" && !prefs.englishFamily { narrator = "" }
                }
                Picker("旁白", selection: $narrator) {
                    Text("系统旁白").tag("")
                    ForEach(client.activeVoices) { voice in Text(voice.label).tag(voice.voiceRevisionId) }
                }
            }
            }
            if let selected = client.activeVoices.first(where: { $0.voiceRevisionId == narrator }) {
                Text("计划用\(selected.label)讲故事，可在更多设置中换声。").font(.footnote)
            }
            Toggle("同意发送主题、年龄段、兴趣、虚构名字、主角形象与伙伴用于创作", isOn: $providerDisclosure)
            Text("国内服务使用千问，海外服务使用 GPT。请勿输入孩子的真实姓名或个人信息。")
                .font(.footnote).foregroundStyle(.secondary)
            if let allowance {
                Text(allowance.availableStories == 0
                     ? "绘本额度已用完。可在家长空间的「购买与恢复」解锁更多故事。"
                     : "可用绘本名额 \(allowance.availableStories) / \(allowance.storyLimit)")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !moonProject { OutlineThemePicker(selection: $theme, english: language.hasPrefix("en")) }
            if !providerDisclosure {
                Text("查看云端大纲前，请先阅读并同意上方的创作授权。").font(.footnote)
            }
            Button("先看故事大纲") {
                run {
                    var input: [String: Any] = [
                        "theme": theme, "template": theme, "idea": idea, "portrait": storyLook.portrait, "language": language,
                        "interests": interests, "ageBand": ageBand, "pageCount": pageCount, "requestId": request.uuidString.lowercased(),
                    ]
                    if moonProject { input["moonEdition"] = true }
                    if !previousStory.isEmpty { input["previousStory"] = previousStory }
                    if portraitID == nil && finalLook.modern { input["referenceVersion"] = 5 }
                    input["layers"] = portraitID == nil ? finalLook.layers : []
                    input["autoDress"] = false
                    let nickname = character.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !nickname.isEmpty { input["character"] = nickname }
                    else if portraitID == nil {
                        input["character"] = finalLook.heroName(english: language == "en")
                    }
                    if let portraitID { input["portraitID"] = portraitID }
                    if !narrator.isEmpty { input["voiceRevisionId"] = narrator }
                    if !moonProject, let style = twistStyle, !style.isEmpty { input["twistStyle"] = style }
                    showOutline(try await sendPlan("", input))
                }
            }
            .disabled((moonProject && !client.activeVoices.contains { $0.voiceRevisionId == narrator }) || !providerDisclosure || theme.isEmpty || operation != nil || (portraitID == nil && store.family?.profileID == nil))
        }
        .onChange(of: interests) { request = UUID() }
        .onChange(of: storyLook.fingerprint) { request = UUID() }
        .onChange(of: portraitID) { request = UUID() }
        .onChange(of: theme) { request = UUID() }
        .onChange(of: character) { request = UUID() }
        .onChange(of: language) { request = UUID() }
        .onChange(of: pageCount) { request = UUID() }
        .onChange(of: narrator) { request = UUID() }
    }

    private func workflow(_ story: ReadAlongStoryJob) -> some View {
        Group {
            storyProgress(story)
            if let review = story.brief.editorReview, ["sample", "review_text", "review_art"].contains(story.state) {
                if review.mode == "ai" {
                    let pages = review.revisedPages.map { String($0) }.joined(separator: "、")
                    Label(pages.isEmpty ? "AI 编辑已审读全书" : "AI 编辑已修订第 \(pages) 页并复审通过",
                          systemImage: "text.book.closed")
                        .font(.subheadline)
                } else {
                    Text("体验稿已做基础检查，未调用 AI 编辑。").font(.footnote)
                }
            }
            if let look = story.brief.snapshot {
                HStack(spacing: 12) {
                    CottagePortrait(portrait: look.portrait, size: 52, hat: look.chosen("帽子"))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("本书角色 · " + look.storyCastDescription).font(.subheadline.bold())
                        Text(story.brief.moonEdition == true ? "请检查主角穿搭和伙伴是否符合分镜。" : "绘本锁定主角形象与陪伴伙伴，服装随故事场景自然搭配。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if story.state == "sample" {
                Text("先核对主角、穿搭和第一幕。确认后继续制作。")
                Text(story.pages.first ?? "")
                ReadAlongIllustrationPreview(path: path(story) + "/art/1", number: 1) { loadedArt.insert(artKey(story, 1)) }
                Button("喜欢这个样子，继续画") { run { select(try await update(story, "approve")) } }
                .disabled(!loadedArt.contains(artKey(story, 1)) || operation != nil)
                Button("放弃制作，释放名额", role: .destructive) {
                    run {
                        _ = try await update(story, "discard")
                        job = nil
                        await loadJobs()
                        await loadAllowance()
                    }
                }
            }
            if story.state == "review_art" {
                Button("刷新最新稿件") {
                    run { select(try await client.decode(ReadAlongStoryJob.self, path(story))) }
                }.disabled(operation != nil)
            }
            if story.state == "review_art" && story.brief.moonEdition != true {
                DisclosureGroup(edited == story.pages ? "修改故事文字" : "有未保存的修改") {
                    storyTextReview(story)
                }
            } else {
                storyTextReview(story)
            }
            storyArtReview(story)
            storyRestartActions(story)
            storyAudioAndSave(story)
            returnToStoriesButton
        }
    }

    private func storyProgress(_ story: ReadAlongStoryJob) -> some View {
        Section {
            LabeledContent(story.title ?? story.brief.theme, value: status(story.state))
            if story.state == "review_art" {
                Text("确认后，孩子就能在书架听这本绘本。").font(.footnote).foregroundStyle(.secondary)
            }
            if story.state == "queued_art" || story.state == "drawing" {
                ProgressView(value: Double(story.art.count), total: Double(story.brief.pageCount))
            }
            if let progress = story.segmentProgress, progress.total > 0 {
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
            }
            if let pollNotice, story.running {
                Label(pollNotice, systemImage: "wifi.exclamationmark")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if story.running {
                Button("刷新进度") {
                    refreshStoryProgress(story)
                }.disabled(operation != nil)
            }
            if let error = story.error { Text(errorText(error)).foregroundStyle(.red) }
            if story.error == "story_segment_preparation_failed" {
                Button("重试未成功的旁白片段") { run { select(try await update(story, "retryaudio")) } }
                    .disabled(operation != nil)
            }
        }
    }

    @ViewBuilder private func storyTextReview(_ story: ReadAlongStoryJob) -> some View {
        if story.state == "review_text" || (story.state == "review_art" && story.brief.moonEdition != true) {
            Section("审核文字") {
                ForEach(edited.indices, id: \.self) { index in
                    TextField("第 \(index + 1) 页", text: $edited[index], axis: .vertical)
                        .accessibilityLabel("编辑第 \(index + 1) 页")
                }
                if story.state == "review_text" || edited != story.pages {
                    Button(story.state == "review_art" ? "保存改字" : "保存文字并生成插图") {
                        stopSegmentPreview()
                        segmentJob = nil
                        run {
                            if story.state == "review_art" {
                                select(try await update(story, "edit", ["pages": edited, "keepArt": true]))
                            } else {
                                let saved = try await update(story, "edit", ["pages": edited])
                                select(saved)
                                select(try await update(saved, "illustrate"))
                            }
                        }
                    }.disabled(operation != nil)
                }
            }
        }
    }

    private func artKey(_ story: ReadAlongStoryJob, _ page: Int) -> String {
        story.id + "|" + (story.reviewKey ?? "") + "|" + String(page)
    }

    @ViewBuilder private func artChoice(_ story: ReadAlongStoryJob, page: Int) -> some View {
        let key = artKey(story, page)
        ReadAlongIllustrationPreview(path: path(story) + "/art/\(page)", number: page) {
            loadedArt.insert(key)
        }.id(key)
        if story.candidatePage == page {
            Text("第 \(page) 页 · 新插图").font(.headline)
            ReadAlongIllustrationPreview(path: path(story) + "/candidate/\(page)", number: page) {
                loadedArt.insert(key + "|new")
            }.id(key + "|new")
            Button("采用新图") { run { select(try await update(story, "accept/\(page)")) } }
                .disabled(operation != nil || !loadedArt.contains(key + "|new"))
            Button("保留原图") { run { select(try await update(story, "keep/\(page)")) } }
                .disabled(operation != nil)
        } else if story.candidatePage == nil && story.canRedraw != false {
            Menu("修改第 \(page) 页 · 不另扣名额") {
                repairButton("人物不像", "identity", story, page)
                repairButton("伙伴不对", "companion", story, page)
                repairButton("服装不搭", "clothes", story, page)
                repairButton("场景不对", "scene", story, page)
                Button("整页重绘") { run { select(try await update(story, "redraw/\(page)")) } }
            }
                .disabled(operation != nil)
        }
    }

    private func repairButton(_ label: String, _ focus: String, _ story: ReadAlongStoryJob, _ page: Int) -> some View {
        Button(label) {
            run { select(try await update(story, "redraw/\(page)", ["focus": focus])) }
        }
    }

    private func canPublishPages(_ story: ReadAlongStoryJob) -> Bool {
        story.art == Array(1...story.brief.pageCount) && story.candidatePage == nil &&
        edited == story.pages && focusPages(story).allSatisfy { loadedArt.contains(artKey(story, $0)) }
    }

    private func canPublish(_ story: ReadAlongStoryJob) -> Bool {
        canPublishPages(story) &&
        operation == nil && !["queued", "running"].contains(segmentJob?.state ?? "")
    }

    private func voiceVariant(_ story: ReadAlongStoryJob) -> NarrationVariant {
        let prefs = NarratorSettings.load(owner: client.narrationCacheScope)
        let context = NarrationContext(language: story.brief.language == "en" ? .en : .zh,
                                       scene: narrationScene, emotion: story.emotion ?? "habit")
        let role = prefs.select(context, months: store.ageMonths, hasFamily: false,
                                minute: NarratorSettings.localMinute())
        return NarrationVariant(role: role, accent: prefs.accent)
    }

    private func focusPages(_ story: ReadAlongStoryJob) -> [Int] {
        story.art.filter { story.reviewNotes?[String($0)] != nil }
    }

    nonisolated static func reviewReason(_ code: String) -> String {
        switch code {
        case "emotion": "这里情绪比较强烈，看看宝贝能否接受。"
        case "outfit": "部分穿搭被遮挡，请核对衣服和配饰。"
        case "prop": "请核对画面中的关键物品和正文。"
        case "expression": "请看看表情是否符合这段故事。"
        case "text_edited": "本页文字已修改，请顺眼确认与画面是否匹配"
        case "continuity": "整本联排检查提示本页画风或角色略有偏差，建议查看或重绘"
        case "manual": "旧稿缺少自动检查记录，请核对图文。"
        default: "有细节需要家长核对。"
        }
    }

    @ViewBuilder private func reviewPage(_ story: ReadAlongStoryJob, page: Int) -> some View {
        Text("第 \(page) 页").font(.headline)
        if let code = story.reviewNotes?[String(page)] {
            Label(Self.reviewReason(code), systemImage: "eye").font(.subheadline)
        }
        artChoice(story, page: page)
        if story.pages.indices.contains(page - 1) {
            Text(story.pages[page - 1])
            if let cues = story.resolvedInteractionCues, cues.indices.contains(page - 1) {
                let cue = cues[page - 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !cue.isEmpty {
                    Label(cue, systemImage: "sparkles")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if !narrator.isEmpty && allowance?.paid == true {
                revoiceMenu(story, page: page)
            }
        }
    }

    private func reviewThumbnailStrip(_ story: ReadAlongStoryJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("快速扫一眼全书画风，点击任意页可展开查看或修改")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(story.art, id: \.self) { page in
                        let selected = inspectedReviewPage == page && !showAllReviewPages
                        Button {
                            if inspectedReviewPage == page && !showAllReviewPages {
                                inspectedReviewPage = nil
                            } else {
                                showAllReviewPages = false
                                inspectedReviewPage = page
                            }
                        } label: {
                            ReadAlongReviewThumbnail(
                                path: path(story) + "/art/\(page)",
                                page: page,
                                selected: selected
                            )
                            .id(artKey(story, page))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder private func storyArtReview(_ story: ReadAlongStoryJob) -> some View {
        if story.state == "review_art" && edited == story.pages {
            let focus = focusPages(story)
            let priority = story.art.filter { focus.contains($0) || story.candidatePage == $0 }
            let others = story.art.filter { !priority.contains($0) }
            Section("整本预览 · \(story.art.count) 页") {
                if let left = story.redrawsRemaining {
                    Text("还可主动重绘 \(left) 次 · 自动修图不占次数").font(.footnote)
                    if left > 0 { Text("开始重绘就会使用一次，保留原图也会计次。").font(.caption) }
                }
                if story.aiReviewed == true {
                    Label(focus.isEmpty ? "AI 初审完成，未发现需特别留意的页面" : "AI 初审完成，建议看看这 \(focus.count) 页",
                          systemImage: focus.isEmpty ? "checkmark.circle" : "eye")
                } else {
                    Text("本稿没有完整的 AI 初审记录，请家长核对后整本确认。")
                }
                if focus.isEmpty && !story.art.isEmpty {
                    reviewThumbnailStrip(story)
                    if let inspected = inspectedReviewPage,
                       story.art.contains(inspected),
                       !priority.contains(inspected),
                       !showAllReviewPages {
                        HStack {
                            Text("正在查看第 \(inspected) 页").font(.footnote).foregroundStyle(.secondary)
                            Spacer()
                            Button("收起") { inspectedReviewPage = nil }.font(.footnote)
                        }
                        reviewPage(story, page: inspected)
                    }
                }
                ForEach(priority, id: \.self) { page in reviewPage(story, page: page) }
                if !others.isEmpty {
                    DisclosureGroup(priority.isEmpty ? "翻看整本图文" : "查看其余 \(others.count) 页", isExpanded: $showAllReviewPages) {
                        ForEach(others, id: \.self) { page in reviewPage(story, page: page) }
                    }
                }
            }
            Section("选择旁白") {
                segmentStatus
                Picker("故事场景", selection: $narrationScene) {
                    ForEach(StoryScene.allCases, id: \.self) { scene in Text(scene.title).tag(scene) }
                }
                Picker("声音", selection: $narrator) {
                    if story.brief.moonEdition != true { Text("系统旁白 · " + voiceVariant(story).title).tag("") }
                    ForEach(client.activeVoices) { voice in Text(voice.label).tag(voice.voiceRevisionId) }
                }
                Button("确认整本并上架") {
                    stopSegmentPreview()
                    run {
                        var body: [String: Any] = ["confirm": true]
                        guard canPublishPages(story) else { throw VoiceFailure("请先查看提示页并完成选图。") }
                        body["focusPages"] = focusPages(story)
                        body["scene"] = narrationScene.rawValue
                        if !narrator.isEmpty { body["voiceRevisionId"] = narrator }
                        else { body["voiceVariant"] = voiceVariant(story).key }
                        let next = try await update(story, "publish", body)
                        select(next)
                        if next.state == "ready" { try await save(next) }
                    }
                }.disabled(!canPublish(story) || (story.brief.moonEdition == true && narrator.isEmpty))
                if !canPublish(story) && operation == nil { Text("请等待提示页加载完毕，并完成选图和配音检查。").font(.footnote) }
            }
        }
    }

    @ViewBuilder private func storyRestartActions(_ story: ReadAlongStoryJob) -> some View {
        if ["review_text", "review_art", "failed"].contains(story.state), story.bookId == nil {
            if let remaining = story.restartsRemaining, remaining > 0 {
                Button("整本重走 · 余 \(remaining) 次，不另扣") {
                    let token = restartRequest.uuidString.lowercased()
                    run {
                        select(try await update(story, "restart", ["requestId": token]))
                        restartRequest = UUID()
                        segmentJob = nil
                    }
                }.disabled(operation != nil)
            }
            Button("放弃本次生成并释放名额", role: .destructive) {
                run {
                    _ = try await update(story, "discard")
                    job = nil
                    await loadJobs()
                    await loadAllowance()
                }
            }.disabled(operation != nil)
        }
    }

    @ViewBuilder private func storyAudioAndSave(_ story: ReadAlongStoryJob) -> some View {
        if story.state == "failed" && story.error != "art_budget" {
            Button("从失败步骤重试") { run { select(try await update(story, "retry")) } }.disabled(operation != nil)
        }
        if (story.state == "audio" || story.state == "audio_failed"), let audio = story.audioJobId {
            VoiceJobView(jobID: audio) { _ in }
        }
        if story.state == "audio_failed" {
            if story.systemNarration == true {
                Button("重试合成旁白") {
                    run { select(try await update(story, "publish", ["retry": true])) }
                }.disabled(operation != nil)
            }
            if story.brief.moonEdition == true {
                Button("重试家庭声音配音") {
                    run { select(try await update(story, "publish", ["voiceRevisionId": narrator])) }
                }.disabled(operation != nil || narrator.isEmpty)
            } else {
            Button("改用临时设备朗读并保存") {
                run {
                    let next = try await update(story, "publish", ["useTemporarySpeech": true])
                    select(next)
                    if next.state == "ready" { try await save(next) }
                }
            }.disabled(operation != nil)
            }
        }
        if story.state == "ready" {
            if savedVersion == story.versionId {
                Label("已保存到我的书架", systemImage: "checkmark.circle")
                if let book = store.readAlongBooks.first(where: { $0.versionID == story.versionId }) {
                    let action = book.listeningAction(store: store)
                    NavigationLink(action.title) {
                        LibraryReaderView(store: store, book: book, autoplay: action.play)
                    }
                }
            } else {
                Button("保存到我的书架") { run { try await save(story) } }.disabled(operation != nil)
            }
        }
    }

    private var returnToStoriesButton: some View {
        Button("返回我的创作") {
            job = nil
            segmentJob = nil
            segmentTarget = nil
            pollNotice = nil
            showAllReviewPages = false
            inspectedReviewPage = nil
            stopSegmentPreview()
            request = UUID()
            run { await loadJobs() }
        }.disabled(operation != nil)
    }

    private func revoiceMenu(_ story: ReadAlongStoryJob, page: Int) -> some View {
        let text = ReadAlongTimeline.sentences(story.pages[page - 1])
        return Menu("重读第 \(page) 页的某段 · 使用重做额度", systemImage: "waveform") {
            ForEach(Array(text.enumerated()), id: \.offset) { index, sentence in
                Button(sentence) {
                    stopSegmentPreview()
                    segmentTarget = "第 \(page) 页 · 第 \(index + 1) 段"
                    run {
                        let result = try await client.object(path(story) + "/revoice/\(page)", "POST", [
                            "reviewKey": story.reviewKey ?? "", "segment": index, "voiceRevisionId": narrator,
                            "requestId": UUID().uuidString.lowercased(),
                        ])
                        segmentJob = try JSONDecoder().decode(ReadAlongSegmentJob.self, from: JSONSerialization.data(withJSONObject: result))
                    }
                }
            }
        }
        .disabled(operation != nil || ["queued", "running"].contains(segmentJob?.state ?? ""))
    }

    @ViewBuilder private var segmentStatus: some View {
        if let segmentJob, let segmentTarget {
            LabeledContent(segmentTarget, value: segmentJob.state == "succeeded" ? "重读已完成" :
                         segmentJob.state == "failed" ? "重读失败" : "正在重读")
            if segmentJob.state == "succeeded" {
                Button("试听重读音频") {
                    run {
                        try await playSegment(segmentJob.id)
                    }
                }.disabled(operation != nil)
                Button("停止试听") { stopSegmentPreview() }
            } else if segmentJob.state == "failed" {
                Button("重试这一段") {
                    run {
                        let result = try await client.object("/read-along/segments/" + segmentJob.id + "/retry", "POST", [:])
                        let next = try JSONDecoder().decode(ReadAlongSegmentJob.self, from: JSONSerialization.data(withJSONObject: result))
                        self.segmentJob = next
                        await watchSegment(next)
                    }
                }.disabled(operation != nil)
            }
        }
    }

    private func watchSegment(_ item: ReadAlongSegmentJob) async {
        var current = item
        do {
            while ["queued", "running"].contains(current.state) {
                try await Task.sleep(for: .seconds(1))
                current = try await client.decode(ReadAlongSegmentJob.self, "/read-along/segments/" + item.id)
                guard segmentJob?.id == item.id else { return }
                segmentJob = current
            }
        } catch is CancellationError {} catch {
            if segmentJob?.id == item.id { segmentJob = nil; problem = error.localizedDescription }
        }
    }

    private func playSegment(_ id: String) async throws {
        let audio = try await client.storySegmentAudio(id)
        guard phase == .active else { return }
        stopSegmentPreview()
        let player = try AVAudioPlayer(data: audio)
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        guard player.play() else { throw VoiceFailure("暂时无法播放重读音频。") }
        segmentPlayer = player
    }

    private func stopSegmentPreview() {
        segmentPlayer?.stop()
        segmentPlayer = nil
    }

    private func path(_ story: ReadAlongStoryJob) -> String { Self.route + "/" + story.id }

    private func update(_ story: ReadAlongStoryJob, _ action: String, _ body: [String: Any] = [:]) async throws -> ReadAlongStoryJob {
        var input = body
        input["reviewKey"] = story.reviewKey
        return try await send(path(story) + "/" + action, body: input)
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

    private func refreshStoryProgress(_ story: ReadAlongStoryJob) {
        run {
            let latest = try await client.decode(ReadAlongStoryJob.self, path(story))
            pollNotice = nil
            select(latest)
            if latest.running { pollNonce = UUID() }
        }
    }

    private func poll(_ identifier: String) async {
        var consecutiveFailures = 0
        var nextDelay = 2
        defer { pollNotice = nil }
        while !Task.isCancelled, job?.id == identifier {
            do {
                try await Task.sleep(for: .seconds(nextDelay))
                let latest = try await client.decode(ReadAlongStoryJob.self, Self.route + "/" + identifier)
                guard job?.id == identifier else { return }
                consecutiveFailures = 0
                nextDelay = 2
                pollNotice = nil
                problem = nil
                if latest.running { job = latest; continue }
                select(latest)
                return
            } catch is CancellationError {
                return
            } catch {
                guard job?.id == identifier else { return }
                if !client.connected || !client.isParentSession {
                    pollNotice = nil
                    problem = error.localizedDescription
                    return
                }
                consecutiveFailures += 1
                if let retryDelay = ReadAlongPollBackoff.delaySeconds(forFailureCount: consecutiveFailures) {
                    nextDelay = retryDelay
                    pollNotice = "网络波动，正在自动重连…（第 \(consecutiveFailures)/\(ReadAlongPollBackoff.maxConsecutiveFailures) 次）"
                    continue
                }
                pollNotice = nil
                problem = error.localizedDescription
                return
            }
        }
    }

    private func select(_ selection: ReadAlongStoryJob) {
        let isNewStory = job?.id != selection.id
        job = selection
        edited = selection.pages
        if !selection.running { pollNotice = nil }
        if selection.state != "review_art" {
            showAllReviewPages = false
            inspectedReviewPage = nil
        }
        if isNewStory {
            loadedArt = []
            showAllReviewPages = false
            inspectedReviewPage = nil
            narrationScene = selection.scene ?? .anytime
            let preferred = selection.brief.voiceRevisionId
            narrator = client.activeVoices.first { $0.voiceRevisionId == preferred }?.voiceRevisionId ?? ""
        }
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

    private func save(_ source: ReadAlongStoryJob, recheck: Bool = false) async throws {
        guard recheck || savedVersion != source.versionId else { return }
        let generation = client.generation
        // Publishing and recent-job summaries can omit the per-page hashes.
        // Get the exact reviewed version before replacing any local page.
        let story: ReadAlongStoryJob
        if source.artDigests == nil {
            story = try await client.decode(ReadAlongStoryJob.self, path(source))
            guard client.generation == generation, story.versionId == source.versionId,
                  story.reviewKey == source.reviewKey else { throw LibraryError.immutableVersion }
        } else {
            story = source
        }
        guard story.state == "ready", let profile = store.family?.profileID, let book = story.bookId,
              let version = story.versionId, let hash = story.contentHash, let title = story.title,
              story.art == Array(1...story.brief.pageCount) else { throw LibraryError.invalidBook }
        defer { restoreStatus = nil }
        let scope = StoryIllustrationStore.Scope(profile: profile, book: book, version: version)
        if let digests = story.artDigests, digests.count != story.art.count { throw LibraryError.invalidBook }
        for page in story.art {
            try Task.checkCancellation()
            let digest = story.artDigests?[page - 1]
            if let digest, StoryIllustrationStore.hasReadAlong(page: page, digest: digest, in: scope) { continue }
            restoreStatus = "正在恢复插图 · 第 \(page) / \(story.art.count) 页"
            let image = try await ReadAlongIllustrationPreview.fetch(path(story) + "/art/\(page)")
            guard generation == client.generation, store.family?.profileID == profile else { throw CancellationError() }
            if let digest, !VerifiedAudioFile.matches(image, digest: digest) {
                throw VoiceFailure("第 \(page) 页插图校验失败，请重试。")
            }
            try StoryIllustrationStore.saveReadAlong(image, page: page, in: scope)
        }
        restoreStatus = "正在检查绘本版本与旁白"
        try Task.checkCancellation()
        guard client.generation == generation, store.family?.profileID == profile else { throw CancellationError() }
        let locale = story.brief.language == "en" ? "en-US" : "zh-CN"
        guard client.generation == generation, let owner = client.narrationCacheScope else { throw CancellationError() }
        let fresh = try await client.decode(ReadAlongStoryJob.self, path(story))
        guard fresh.state == "ready", fresh.versionId == version, fresh.contentHash == hash,
              !Task.isCancelled, client.generation == generation, store.family?.profileID == profile else {
            throw LibraryError.immutableVersion
        }
        let ages: (Int, Int)
        switch story.brief.ageBand {
        case "0-23": ages = (0, 23)
        case "24-47": ages = (24, 47)
        case "48-71": ages = (48, 71)
        case "72+": ages = (72, Int.max)
        default: ages = (24, 71)
        }
        if story.brief.moonEdition == true {
            guard let edition = fresh.editionId ?? fresh.laterEditionId else { throw LibraryError.invalidBook }
            restoreStatus = "正在准备整本家庭旁白"
            client.bindReadAlongVersion(book: book, version: version, contentHash: hash)
            let local = VoiceBook(id: book, versionID: version, title: title, locale: locale, ageMonths: ages.0,
                                  pages: story.pages, isTemplate: false)
            let versions = try await client.narrations(for: local)
            guard let selected = versions.first(where: { $0.editionId == edition }) else {
                throw VoiceFailure("家庭旁白已不可用，请检查音色授权。")
            }
            try await client.prepareCachedEdition(selected, for: local)
            try Task.checkCancellation()
            guard client.generation == generation, client.narrationCacheScope == owner,
                  store.family?.profileID == profile else { throw CancellationError() }
        }
        try store.publishApproved(bookID: book, versionID: version, title: title, language: locale,
                                  minAgeMonths: ages.0, maxAgeMonths: ages.1, pages: story.pages,
                                  topic: ReadAlongTopic(category: story.brief.theme), cloudOwner: owner,
                                  seriesId: story.brief.seriesId, episodeNo: story.brief.episodeNo)
        let localPrefs = ReadAlongLocalPreferences(profile: profile)
        if let look = story.brief.snapshot {
            localPrefs.remember(look, version: version)
        }
        let readingGuide = StoryReadingGuide(
            refrain: fresh.resolvedRefrain ?? story.resolvedRefrain,
            interactionCues: fresh.resolvedInteractionCues ?? story.resolvedInteractionCues
        )
        if !readingGuide.isEmpty {
            localPrefs.remember(readingGuide, version: version)
        }
        client.bindReadAlongVersion(book: book, version: version, contentHash: hash)
        savedVersion = version
        if story.systemNarration == true {
            do {
                let audio = ReadAlongApprovedAudio.Story(version: version, language: locale, pages: story.pages,
                                                         cacheScope: client.narrationCacheScope)
                if !ReadAlongApprovedAudio.hasEdition(audio) { try await ReadAlongApprovedAudio.download(audio) }
            } catch is CancellationError { throw CancellationError() }
            catch { problem = "绘本已保存，系统旁白暂未下载。可以在播放页重试。" }
        }
        try Task.checkCancellation()
        guard client.generation == generation, client.narrationCacheScope == owner,
              store.family?.profileID == profile else { throw CancellationError() }
        if let edition = fresh.editionId ?? fresh.laterEditionId {
            restoreStatus = "正在验证并下载家庭旁白"
            let preferences = ReadAlongLocalPreferences(profile: profile)
            if story.brief.moonEdition == true { preferences.setNarration(edition, for: version); return }
            if preferences.narration(for: version) == nil { preferences.setNarration(edition, for: version) }
            let local = VoiceBook(id: book, versionID: version, title: title, locale: locale, ageMonths: ages.0,
                                  pages: story.pages, isTemplate: false)
            do {
                let versions = try await client.narrations(for: local)
                if let selected = versions.first(where: { $0.editionId == edition }) {
                    try await client.prepareCachedEdition(selected, for: local)
                } else {
                    problem = "已恢复图文。原旁白不可用，请手动选择其他声音。"
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problem = "绘本已保存。家庭旁白暂未缓存，可以主动选择临时朗读。"
            }
        }
    }

    private func status(_ state: String) -> String {
        switch state {
        case "discarded": "已放弃"
        case "queued_text", "writing": "正在写故事并检查文稿"
        case "review_text": "等待审核文字"
        case "queued_art", "drawing": "正在画插图"
        case "sample": "确认首张插画"
        case "review_art": "等待审核插图"
        case "preparing_audio", "audio": "正在合成声音"
        case "audio_failed": "合成暂未完成"
        case "ready": "生成完成"
        default: "生成暂未完成"
        }
    }

    private func errorText(_ error: String) -> String {
        switch error {
        case "content_safety_rejected", "content_exceeds_age_band":
            "故事未通过内容或适龄检查，无法进入儿童书架。"
        case "outline_duplicate": "新创意与之前太像，请重试或找回上一版。"
        case "art_budget": "本书已达到制作预算上限，请放弃本次制作或联系家长支持。"
        case "editor_review_failed": "这版故事未通过编辑审稿，已暂停绘制。请调整故事设定或重新创作。"
        case "editor_review_invalid": "编辑审稿结果不完整，已暂停绘制，请重试。"
        case "art_check": "画面和故事不一致，请重试这一页。"
        case "story_review_required": "请刷新稿件并查看最新提示后再确认整本。"
        case "art_unsafe": "画面未通过安全检查，已拦截。"
        case "redraw_failed": "新插图生成失败，原图已保留。请查看剩余重绘次数。"
        case "story_segment_preparation_failed":
            "部分旁白未合成。可以重读相应片段，或用设备朗读。"
        case "story_provider_mode_changed":
            "声音伴读服务配置已更新，请返回并重新提交。"
        default:
            "这个步骤暂未完成。可在现有进度上重试。"
        }
    }
}

@MainActor
private struct ReadAlongArchiveCover: View {
    let path: String
    @State private var thumbnail: UIImage?

    var body: some View {
        ZStack {
            if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() }
            else { Image(systemName: "book.closed.fill").foregroundStyle(.secondary) }
        }
        .frame(width: 72, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .accessibilityHidden(true)
        .task(id: path) {
            guard let data = try? await ReadAlongIllustrationPreview.fetch(path),
                  !Task.isCancelled, let image = UIImage(data: data) else { return }
            thumbnail = image.preparingThumbnail(of: CGSize(width: 240, height: 180))
        }
    }
}

@MainActor
private struct ReadAlongReviewThumbnail: View {
    let path: String
    let page: Int
    let selected: Bool
    @State private var thumbnail: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.secondary.opacity(0.12))
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else if failed {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .frame(width: 88, height: 66)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(selected ? Color.accentColor : Color.secondary.opacity(0.25),
                            lineWidth: selected ? 2.5 : 1)
            )

            Text("\(page)")
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.65), in: Capsule())
                .padding(4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(page) 页缩略图")
        .accessibilityHint("点击展开查看或修改第 \(page) 页")
        .task(id: path) {
            failed = false
            do {
                let data = try await ReadAlongIllustrationPreview.fetch(path)
                try Task.checkCancellation()
                guard let image = UIImage(data: data) else { failed = true; return }
                thumbnail = image.preparingThumbnail(of: CGSize(width: 240, height: 180)) ?? image
            } catch is CancellationError {
            } catch {
                failed = true
            }
        }
    }
}

@MainActor
private struct ReadAlongIllustrationPreview: View {
    let path: String
    let number: Int
    let onLoaded: () -> Void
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
            do {
                let data = try await Self.fetch(path)
                try Task.checkCancellation()
                image = UIImage(data: data)
                onLoaded()
            }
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

struct OutlineThemePicker: View {
    @Binding var selection: String
    let english: Bool

    var body: some View {
        if FamilyScenario.all.isEmpty {
            Text("故事模板未安装，请更新应用。")
        } else {
            Menu {
                ForEach(FamilyScenario.all) { item in
                    Button(english ? item.en : item.zh) { selection = item.id }
                }
            } label: {
                HStack {
                    if let choice = FamilyScenario.all.first(where: { $0.id == selection }) {
                        Text(english ? choice.en : choice.zh)
                    } else {
                        Text("先选一个故事主题")
                    }
                    Image(systemName: "chevron.up.chevron.down")
                }.font(.subheadline.bold()).frame(minHeight: 44)
            }.accessibilityHint("选择故事主题后可查看大纲")
        }
    }
}

struct FamilyChoices: View {
    @Binding var selection: String
    let english: Bool
    private let palette = SproutTheme.day

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if FamilyScenario.all.isEmpty { Text("故事模板未安装，请更新应用。") }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 134))], spacing: 10) {
                ForEach(FamilyScenario.all) { item in
                    Button { selection = item.id } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: item.id == selection ? "checkmark.circle.fill" : item.icon)
                            Text(item.title).font(.headline)
                            Text(english ? item.en : item.zh).font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12).frame(maxWidth: .infinity, minHeight: 102, alignment: .leading)
                        .foregroundStyle(item.id == selection ? Color.white : palette.ink)
                        .background(item.id == selection ? palette.accent : palette.lavender,
                                    in: RoundedRectangle(cornerRadius: 18))
                    }.buttonStyle(.plain).accessibilityAddTraits(item.id == selection ? .isSelected : [])
                }
            }
        }
    }
}

private struct PortraitShelf: Decodable {
    struct Item: Decodable, Identifiable {
        let id: String
        let image: Data
    }
    let items: [Item]
    let provider: String
}

@MainActor
private struct FamilyPortraitEditor: View {
    @ObservedObject var client: FamilyVoiceClient
    @Binding var selected: String?
    @State private var shelf: PortraitShelf?
    @State private var choice: PhotosPickerItem?
    @State private var candidate: Data?
    @State private var revoke: String?
    @State private var processing = false
    @State private var message: String?
    private let route = "/read-along/portraits"

    var body: some View {
        DisclosureGroup(selected == nil ? "用照片做卡通主角（可选）" : "已选专属卡通主角") {
            if let shelf {
                saved(shelf)
                if shelf.items.count < 3 {
                    PhotosPicker(selection: $choice, matching: .images) {
                        Label("在本机生成卡通形象", systemImage: "photo")
                    }
                    Text("请选择一张单人照片。原照仅在设备处理，需支持 Apple 智能的设备。")
                        .font(.footnote)
                    if let candidate, let picture = UIImage(data: candidate) {
                        Image(uiImage: picture).resizable().scaledToFit().frame(height: 140)
                        Text("我确认是孩子的监护人，同意把此卡通图保存到家庭服务，并在绘制和检查插画时交给\(providerName(shelf.provider))处理，直至我撤回。")
                            .font(.footnote)
                        Button("同意并保存卡通图") {
                            Task { await submit(["provider": shelf.provider, "guardianConsent": "cartoon-v1",
                                                 "cartoon": candidate.base64EncodedString()]) }
                        }
                        Button("取消") { self.candidate = nil; choice = nil }
                    }
                }
            }
            if processing { ProgressView() }
            if let message { Text(message).font(.footnote) }
        }
        .disabled(processing)
        .task(id: client.generation) {
            candidate = nil
            shelf = nil
            choice = nil
            do {
                let loaded = try await client.decode(PortraitShelf.self, route)
                try Task.checkCancellation()
                shelf = loaded
                if let id = selected, !loaded.items.contains(where: { $0.id == id }) { selected = nil }
            }
            catch { message = "专属形象暂不可用，可选上方预设主角。" }
        }
        .task(id: choice) {
            guard let choice else { return }
            processing = true
            defer { processing = false }
            candidate = nil
            message = nil
            do {
                guard let data = try await choice.loadTransferable(type: Data.self) else { throw LibraryError.invalidBook }
                let face = try AdventurePortraitImage.prepare(data)
                let result = try await AdventurePortraitImage.aiPortrait(from: face)
                try Task.checkCancellation()
                guard let jpg = UIImage(data: result)?.jpegData(compressionQuality: 0.65),
                      jpg.count < 81000 else { throw LibraryError.invalidBook }
                candidate = jpg
            } catch is CancellationError {} catch {
                message = "未生成卡通形象。请换一张照片或选择预设主角。"
                self.choice = nil
            }
        }
        .alert("撤回卡通图授权？", isPresented: Binding(get: { revoke != nil }, set: { if !$0 { revoke = nil } })) {
            Button("撤回并删除参考图", role: .destructive) {
                if let id = revoke { Task { await submit(["revoke": id]) } }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("相关未上架绘本将停止绘制。已上架作品保留，可在我的绘本中另行删除。") }
    }

    private func providerName(_ code: String) -> String {
        switch code {
        case "dashscope": "阿里云百炼千问"
        case "openai": "OpenAI GPT"
        default: "本地模拟服务"
        }
    }

    @ViewBuilder private func saved(_ shelf: PortraitShelf) -> some View {
        ForEach(shelf.items) { item in
            HStack {
                if let image = UIImage(data: item.image) {
                    Image(uiImage: image).resizable().scaledToFit().frame(width: 60)
                }
                Button(selected == item.id ? "已选 · 改用预设" : "选择") {
                    selected = selected == item.id ? nil : item.id
                }
                Spacer()
                Button("撤回", role: .destructive) { revoke = item.id }
            }.buttonStyle(.borderless)
        }
    }

    private func submit(_ body: [String: Any]) async {
        guard !processing, client.isParentSession else { return }
        let generation = client.generation
        processing = true
        defer { processing = false }
        do {
            let response = try await client.object(route, "POST", body)
            guard generation == client.generation else { return }
            let updated = try JSONDecoder().decode(PortraitShelf.self, from: JSONSerialization.data(withJSONObject: response))
            shelf = updated
            if body["revoke"] == nil { selected = updated.items.first?.id }
            else if let id = selected, !updated.items.contains(where: { $0.id == id }) { selected = nil }
            candidate = nil
            choice = nil
            message = nil
        } catch { message = "操作未完成，请检查连接后再试。" }
    }
}

struct FamilyFormatPicker: View {
    @Binding var pages: Int
    let showDuration: Bool

    private var choices: [Int] {
        pages == 16 ? FamilyLength.options + [16] : FamilyLength.options
    }

    private func label(for count: Int) -> String {
        guard showDuration else { return "\(count) 页" }
        switch count {
        case 6: return "约 1 分"
        case 8: return "约 1.5 分"
        case 10: return "约 2 分"
        case 12: return "约 2.5 分"
        case 16: return "约 3.5 分"
        default: return "\(count) 页"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(showDuration ? "今晚想听多久？" : "本地短篇演示").font(.subheadline.bold())
            Picker("故事长度", selection: $pages) {
                ForEach(choices, id: \.self) { n in
                    Text(label(for: n)).tag(n)
                }
            }.pickerStyle(.segmented)
            if showDuration { Text("共 \(pages) 页 · 预计时长，实际以旁白为准。").font(.footnote) }
        }
    }
}

struct StoryInterestPicker: View {
    @Binding var interests: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最多三项，之后创作会自动沿用").font(.subheadline.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 75))]) {
                ForEach(FamilyLength.tags, id: \.self) { tag in
                    let active = interests.contains(tag)
                    Button {
                        if active { interests.removeAll { $0 == tag } }
                        else if interests.count < 3 { interests.append(tag) }
                    } label: {
                        Text((active ? "✓ " : "") + tag).font(.subheadline.bold())
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(active ? SproutTheme.day.mint : SproutTheme.day.secondarySurface, in: Capsule())
                    }.buttonStyle(.plain).disabled(!active && interests.count >= 3)
                }
            }
        }
    }
}

struct FamilyStoryShelf: View {
    var topic: String? = nil
    var store: LibraryStore? = nil
    var onCreateSameTopic: ((String) -> Void)? = nil
    @State private var sample: CottageSample?
    @State private var pendingCreationTopic: String?
    private var books: [CottageSample] {
        let portrait = (store?.family?.profileID).map { ReadAlongLocalPreferences(profile: $0).outfit.portrait } ?? 1
        return CottageSample.collection.filter { !$0.lines.isEmpty }.map { $0.featuring(portrait) }
    }
    private var shortBooks: [CottageSample] { books.filter(\.isShortStory) }
    private var warmBooks: [CottageSample] { books.filter { !$0.isShortStory } }

    private var shelfSubtitle: String {
        let counts = books.map(\.lines.count)
        let pageRange: String
        if let lo = counts.min(), let hi = counts.max() {
            pageRange = lo == hi ? "每本 \(lo) 页" : "\(lo)–\(hi) 页"
        } else {
            pageRange = "精选篇幅"
        }
        let hasAnyRecorded = books.contains(where: \.hasRecordedAudio)
        let allRecorded = !books.isEmpty && books.allSatisfy(\.hasRecordedAudio)
        let voice = allRecorded ? "AI 朗读" : (hasAnyRecorded ? "AI 朗读 / 本机朗读" : "本机朗读")
        return "\(pageRange) · 约 1–2.5 分钟 · \(voice)"
    }

    private func shelfRow(title: String, subtitle: String, items: [CottageSample]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.bold())
                Text(subtitle).font(.caption2).foregroundStyle(SproutTheme.day.secondary)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(items) { book in
                            Button { sample = book } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    sampleArt(book.cover)
                                        .overlay(alignment: .topTrailing) {
                                            Text("✨ \(book.featuredHeroName)出演")
                                                .font(.caption2.bold())
                                                .foregroundStyle(SproutTheme.day.ink)
                                                .lineLimit(1)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(SproutTheme.day.card.opacity(0.9), in: Capsule())
                                                .padding(6)
                                        }
                                    HStack(spacing: 6) {
                                        Text(book.topic).font(.caption.bold()).foregroundStyle(SproutTheme.day.accent)
                                        Spacer(minLength: 0)
                                        Text("\(book.lines.count) 页 · \(book.editionTime)")
                                            .font(.caption2)
                                            .foregroundStyle(SproutTheme.day.secondary)
                                    }
                                    Text(book.title).font(.subheadline.bold())
                                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                    Text(book.editionLabel)
                                        .font(.caption2.bold())
                                        .foregroundStyle(book.hasRecordedAudio ? SproutTheme.day.accent : SproutTheme.day.secondary)
                                }.frame(width: 184, alignment: .leading).padding(10).modifier(SproutCard())
                            }.buttonStyle(.plain).id(book.id)
                        }
                    }.padding(.vertical, 4)
                }
                .onChange(of: topic, initial: true) {
                    if let topic, items.contains(where: { $0.id == topic }) {
                        proxy.scrollTo(topic, anchor: .leading)
                    }
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("家庭故事 · 中文精选").font(.headline)
                Text(shelfSubtitle).font(.caption).foregroundStyle(SproutTheme.day.secondary)
            }
            if !shortBooks.isEmpty {
                shelfRow(
                    title: "趣味小故事",
                    subtitle: "刷牙、轮流玩、打针和哄奶嘴睡觉",
                    items: shortBooks
                )
            }
            if !warmBooks.isEmpty {
                shelfRow(
                    title: "睡前温情共读",
                    subtitle: "入园、怕黑、想爸爸、二胎，窝被窝慢慢听",
                    items: warmBooks
                )
            }
        }.sheet(item: $sample, onDismiss: {
            if let pending = pendingCreationTopic {
                pendingCreationTopic = nil
                onCreateSameTopic?(pending)
            }
        }) {
            FamilyStoryEntry(
                book: $0,
                store: store,
                onCreateSameTopic: onCreateSameTopic == nil ? nil : { topic in
                    pendingCreationTopic = topic
                    sample = nil
                }
            )
        }
    }
}

func sampleArt(_ path: String) -> some View {
    Group {
        if let url = ReadAlongBook.media(path), let art = UIImage(contentsOfFile: url.path) {
            Image(uiImage: art).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 18))
        }
    }
}

/// Real-time audio-thread synthesizer for soft procedural bedtime ambience.
/// All DSP state is mutated exclusively on the AVAudioSourceNode render thread;
/// cross-thread control parameters are synchronized via OSAllocatedUnfairLock.
private final class BedtimeAmbienceSynth: @unchecked Sendable {
    private struct Control: Sendable {
        var mode: SampleAmbienceMode = .off
        var targetGain: Float = 0
    }

    private let control = OSAllocatedUnfairLock(initialState: Control())
    private let sampleRate: Float
    private let pentatonicHz: [Float] = [523.25, 587.33, 659.25, 783.99, 880.00, 1046.50]

    // Audio-thread-only DSP state (never accessed from MainActor).
    private var cachedControl = Control()
    private var currentGain: Float = 0
    private var rng: UInt64 = 0x517cc1b727220a95
    private var lp1L: Float = 0
    private var lp2L: Float = 0
    private var lp1R: Float = 0
    private var lp2R: Float = 0
    private var rainHP: Float = 0
    private var rainPrev: Float = 0
    private var lfoPhase: Float = 0
    private var chimePhase: Float = 0
    private var chimeHarmonicPhase: Float = 0
    private var chimeFreq: Float = 523.25
    private var chimeEnv: Float = 0
    private var chimeCountdown: Int = 22050
    private var dropPhase: Float = 0
    private var dropFreq: Float = 1400
    private var dropEnv: Float = 0
    private var dropCountdown: Int = 18000

    init(sampleRate: Double = 44100) {
        self.sampleRate = Float(max(8000, sampleRate))
    }

    func update(mode: SampleAmbienceMode, targetGain: Float) {
        control.withLock { state in
            state.mode = mode
            state.targetGain = max(0, min(0.12, targetGain))
        }
    }

    nonisolated func makeSourceNode(format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { [self] _, _, frameCount, audioBufferList in
            self.render(frameCount: Int(frameCount), audioBufferList: audioBufferList)
        }
    }

    private func nextNoise() -> Float {
        var x = rng
        x ^= x << 13
        x ^= x >> 7
        x ^= x << 17
        rng = x
        let unit = Float(x & 0x00ff_ffff) / Float(0x0080_0000)
        return unit - 1.0
    }

    private func render(frameCount: Int, audioBufferList: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        if let latest = control.withLockIfAvailable({ $0 }) {
            cachedControl = latest
        }
        let mode = cachedControl.mode
        let target = cachedControl.targetGain
        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
        guard !buffers.isEmpty, frameCount > 0 else { return noErr }

        let twoPi: Float = .pi * 2
        let invRate = 1.0 / sampleRate
        let leftBuf = buffers[0].mData?.assumingMemoryBound(to: Float.self)
        let rightBuf = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil

        for i in 0..<frameCount {
            currentGain += (target - currentGain) * 0.0005
            if currentGain < 0.00001 && mode == .off {
                leftBuf?[i] = 0
                rightBuf?[i] = 0
                continue
            }

            let white = nextNoise()
            var outL: Float = 0
            var outR: Float = 0

            switch mode {
            case .off:
                outL = 0
                outR = 0

            case .breeze:
                lfoPhase += twoPi * 0.08 * invRate
                if lfoPhase >= twoPi { lfoPhase -= twoPi }
                let swell = 0.65 + 0.35 * sinf(lfoPhase)
                let alpha: Float = 0.018 + 0.012 * swell
                lp1L += alpha * (white - lp1L)
                lp2L += (alpha * 0.85) * (lp1L - lp2L)
                let whiteR = nextNoise()
                lp1R += (alpha * 0.94) * (whiteR - lp1R)
                lp2R += (alpha * 0.80) * (lp1R - lp2R)
                outL = lp2L * 2.4 * swell
                outR = lp2R * 2.4 * swell

            case .rain:
                let alpha: Float = 0.16
                lp1L += alpha * (white - lp1L)
                let hp = 0.96 * (rainHP + lp1L - rainPrev)
                rainPrev = lp1L
                rainHP = hp
                lp2L += 0.24 * (hp - lp2L)

                dropCountdown -= 1
                if dropCountdown <= 0 {
                    let jitter = Int(abs(nextNoise()) * sampleRate * 1.4)
                    dropCountdown = Int(sampleRate * 0.35) + jitter
                    dropFreq = 950 + abs(nextNoise()) * 900
                    dropEnv = 0.18
                    dropPhase = 0
                }
                var droplet: Float = 0
                if dropEnv > 0.0005 {
                    dropPhase += twoPi * dropFreq * invRate
                    if dropPhase >= twoPi { dropPhase -= twoPi }
                    droplet = sinf(dropPhase) * dropEnv
                    dropEnv *= 0.9982
                }
                let whiteR = nextNoise()
                lp1R += 0.15 * (whiteR - lp1R)
                outL = lp2L * 1.15 + droplet
                outR = (lp2L * 0.7 + lp1R * 0.45) + droplet * 0.85

            case .lullaby:
                // Soft warm air bed underneath gentle pentatonic chimes.
                lp1L += 0.015 * (white - lp1L)
                lp2L += 0.012 * (lp1L - lp2L)

                chimeCountdown -= 1
                if chimeCountdown <= 0 {
                    let noteIndex = Int(rng % UInt64(pentatonicHz.count))
                    chimeFreq = pentatonicHz[noteIndex]
                    chimePhase = 0
                    chimeHarmonicPhase = 0
                    chimeEnv = 0.85
                    let extra = Int(abs(nextNoise()) * sampleRate * 1.6)
                    chimeCountdown = Int(sampleRate * 2.2) + extra
                }
                var chime: Float = 0
                if chimeEnv > 0.0004 {
                    chimePhase += twoPi * chimeFreq * invRate
                    chimeHarmonicPhase += twoPi * (chimeFreq * 2.0) * invRate
                    if chimePhase >= twoPi { chimePhase -= twoPi }
                    if chimeHarmonicPhase >= twoPi { chimeHarmonicPhase -= twoPi }
                    chime = (sinf(chimePhase) + 0.16 * sinf(chimeHarmonicPhase)) * chimeEnv
                    chimeEnv *= 0.99992
                }
                let bed = lp2L * 0.55
                outL = bed + chime * 0.72
                outR = bed + chime * 0.66
            }

            leftBuf?[i] = max(-1, min(1, outL * currentGain))
            rightBuf?[i] = max(-1, min(1, outR * currentGain))
        }
        return noErr
    }
}

@MainActor
final class BedtimeAmbienceEngine: ObservableObject {
    nonisolated static let sleepTailDuration = 300

    @Published private(set) var mode: SampleAmbienceMode = .off
    @Published private(set) var sleepTailRemaining: Int = 0

    var isSleepTailActive: Bool { sleepTailRemaining > 0 }

    private let synth = BedtimeAmbienceSynth(sampleRate: 44100)
    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var sleepTailTask: Task<Void, Never>?

    nonisolated static func formattedCountdown(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }

    nonisolated static func sleepTailGainFactor(remainingSeconds: Int, fadeWindowSeconds: Int = 60) -> Float {
        guard remainingSeconds > 0 else { return 0 }
        guard fadeWindowSeconds > 0, remainingSeconds < fadeWindowSeconds else { return 1 }
        return Float(remainingSeconds) / Float(fadeWindowSeconds)
    }

    func setMode(_ newMode: SampleAmbienceMode) {
        sleepTailTask?.cancel()
        sleepTailTask = nil
        sleepTailRemaining = 0
        mode = newMode
        if newMode == .off {
            teardownEngine()
            return
        }
        synth.update(mode: newMode, targetGain: newMode.baseGain)
        startEngineIfNeeded()
    }

    func cancelSleepTailKeepPlaying() {
        guard sleepTailTask != nil || sleepTailRemaining > 0 else { return }
        sleepTailTask?.cancel()
        sleepTailTask = nil
        sleepTailRemaining = 0
        if mode != .off {
            synth.update(mode: mode, targetGain: mode.baseGain)
            startEngineIfNeeded()
        }
    }

    func beginSleepTail(fallbackMode: SampleAmbienceMode = .breeze, duration: Int = BedtimeAmbienceEngine.sleepTailDuration) {
        let activeMode = mode == .off ? fallbackMode : mode
        guard activeMode != .off, duration > 0 else { return }
        sleepTailTask?.cancel()
        mode = activeMode
        sleepTailRemaining = duration
        synth.update(mode: activeMode, targetGain: activeMode.baseGain)
        startEngineIfNeeded()

        sleepTailTask = Task { @MainActor [weak self] in
            var remaining = duration
            while remaining > 0 && !Task.isCancelled {
                guard let self else { return }
                self.sleepTailRemaining = remaining
                let fade = Self.sleepTailGainFactor(remainingSeconds: remaining)
                self.synth.update(mode: activeMode, targetGain: activeMode.baseGain * fade)
                try? await Task.sleep(for: .seconds(1))
                remaining -= 1
            }
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        sleepTailTask?.cancel()
        sleepTailTask = nil
        sleepTailRemaining = 0
        mode = .off
        teardownEngine()
    }

    private func startEngineIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)

        if let engine, engine.isRunning { return }
        teardownEngine()

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2) else { return }
        let newEngine = AVAudioEngine()
        let node = synth.makeSourceNode(format: format)
        newEngine.attach(node)
        newEngine.connect(node, to: newEngine.mainMixerNode, format: format)
        newEngine.prepare()
        do {
            try newEngine.start()
            engine = newEngine
            sourceNode = node
        } catch {
            newEngine.stop()
        }
    }

    private func teardownEngine() {
        synth.update(mode: .off, targetGain: 0)
        if let engine {
            engine.stop()
            if let sourceNode {
                engine.detach(sourceNode)
            }
            engine.reset()
        }
        sourceNode = nil
        engine = nil
    }
}

enum StoryPageSFXKind: String, CaseIterable, Sendable {
    case chime
    case whoosh
    case pop
}

/// Zero-bundle-size procedural theater SFX synthesizer (.chime / .whoosh / .pop, 0.26–0.30 s)
/// kept at gentle low volume and degrading silently on any audio engine failure.
@MainActor
final class StoryPageSFXEngine {
    typealias Kind = StoryPageSFXKind

    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private let sampleRate: Double = 44100

    nonisolated static func synthesizeSamples(for kind: StoryPageSFXKind, sampleRate: Double = 44100, gain: Float = 1.0) -> [Float] {
        let rate = max(8000, sampleRate)
        let clampedGain = max(0, min(1, gain))
        let duration: Double
        switch kind {
        case .chime: duration = 0.30
        case .whoosh: duration = 0.30
        case .pop: duration = 0.26
        }
        let count = Int((duration * rate).rounded())
        guard count > 0 else { return [] }
        var samples = [Float](repeating: 0, count: count)
        let twoPi = Float.pi * 2
        let invRate = Float(1.0 / rate)

        switch kind {
        case .chime:
            let attackFrames = max(1, Int(rate * 0.010))
            let f1: Float = 1046.50
            let f2: Float = 1318.51
            var p1: Float = 0
            var p2: Float = 0
            for i in 0..<count {
                let t = Float(i) * invRate
                let attack = i < attackFrames ? Float(i) / Float(attackFrames) : 1.0
                let decay = expf(-t * 11.5)
                let env = attack * decay
                p1 += twoPi * f1 * invRate
                p2 += twoPi * f2 * invRate
                if p1 >= twoPi { p1 -= twoPi }
                if p2 >= twoPi { p2 -= twoPi }
                let secondNote: Float = t > 0.055 ? 0.55 * sinf(p2) : 0
                let raw = (0.72 * sinf(p1) + secondNote) * env * 0.14 * clampedGain
                samples[i] = max(-0.25, min(0.25, raw))
            }

        case .whoosh:
            var rng: UInt64 = 0x9e3779b97f4a7c15
            var lp1: Float = 0
            var lp2: Float = 0
            for i in 0..<count {
                let progress = Float(i) / Float(max(1, count - 1))
                let env = sinf(Float.pi * progress)
                var x = rng
                x ^= x << 13
                x ^= x >> 7
                x ^= x << 17
                rng = x
                let noise = (Float(x & 0x00ff_ffff) / Float(0x0080_0000)) - 1.0
                let alpha: Float = 0.03 + 0.09 * env
                lp1 += alpha * (noise - lp1)
                lp2 += (alpha * 0.8) * (lp1 - lp2)
                let raw = lp2 * env * 0.42 * clampedGain
                samples[i] = max(-0.20, min(0.20, raw))
            }

        case .pop:
            let attackFrames = max(1, Int(rate * 0.008))
            var phase: Float = 0
            for i in 0..<count {
                let t = Float(i) * invRate
                let progress = Float(i) / Float(max(1, count - 1))
                let attack = i < attackFrames ? Float(i) / Float(attackFrames) : 1.0
                let decay = expf(-t * 15.0)
                let freq: Float = 260 + 520 * powf(progress, 0.7)
                phase += twoPi * freq * invRate
                if phase >= twoPi { phase -= twoPi }
                let raw = sinf(phase) * attack * decay * 0.15 * clampedGain
                samples[i] = max(-0.25, min(0.25, raw))
            }
        }
        return samples
    }

    func play(_ kind: Kind, quiet: Bool = false) {
        let gain: Float = quiet ? 0.35 : 0.85
        let samples = Self.synthesizeSamples(for: kind, sampleRate: sampleRate, gain: gain)
        guard !samples.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let channel = buffer.floatChannelData?[0] {
            for i in 0..<samples.count { channel[i] = samples[i] }
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            let node = try prepareNodeIfNeeded(format: format)
            node.stop()
            node.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
            node.play()
        } catch {
            stop()
        }
    }

    func stop() {
        playerNode?.stop()
        if let engine {
            engine.stop()
            if let playerNode { engine.detach(playerNode) }
            engine.reset()
        }
        playerNode = nil
        engine = nil
    }

    private func prepareNodeIfNeeded(format: AVAudioFormat) throws -> AVAudioPlayerNode {
        if let engine, let playerNode, engine.isRunning {
            return playerNode
        }
        stop()
        let newEngine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        newEngine.attach(node)
        newEngine.connect(node, to: newEngine.mainMixerNode, format: format)
        newEngine.prepare()
        try newEngine.start()
        engine = newEngine
        playerNode = node
        return node
    }
}

private struct SampleIllustrationView: View {
    let path: String
    let animate: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zoomed = false

    private var shouldAnimate: Bool { animate && !reduceMotion }

    var body: some View {
        Group {
            if let url = ReadAlongBook.media(path), let art = UIImage(contentsOfFile: url.path) {
                Image(uiImage: art)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(shouldAnimate && zoomed ? 1.05 : 1.0)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
            }
        }
        .task(id: "\(path)-\(shouldAnimate)") {
            zoomed = false
            guard shouldAnimate else { return }
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 12).repeatForever(autoreverses: true)) {
                zoomed = true
            }
        }
    }
}

@MainActor
private final class SampleAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private struct ActivePlayback {
        let id: ObjectIdentifier
        let player: AVAudioPlayer
        let continuation: CheckedContinuation<Void, Error>
    }

    private var active: ActivePlayback?
    var isActive: Bool { active != nil }

    func play(url: URL, speed: Float = 1) async throws {
        try Task.checkCancellation()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
        let player = try AVAudioPlayer(contentsOf: url)
        player.enableRate = true
        player.rate = speed
        player.prepareToPlay()
        let id = ObjectIdentifier(player)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                stop()
                player.delegate = self
                active = ActivePlayback(id: id, player: player, continuation: continuation)
                guard player.play() else {
                    settle(id, result: .failure(CocoaError(.fileReadCorruptFile)))
                    return
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.settle(id, result: .failure(CancellationError()))
            }
        }
        try Task.checkCancellation()
    }

    func pause() {
        active?.player.pause()
    }

    func resume() -> Bool {
        guard let player = active?.player else { return false }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        return player.play()
    }

    func stop() {
        guard let active else { return }
        settle(active.id, result: .failure(CancellationError()))
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            if flag {
                self?.settle(id, result: .success(()))
            } else {
                self?.settle(id, result: .failure(CocoaError(.fileReadUnknown)))
            }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let id = ObjectIdentifier(player)
        let failure: any Error = error ?? CocoaError(.fileReadCorruptFile)
        Task { @MainActor [weak self] in
            self?.settle(id, result: .failure(failure))
        }
    }

    private func settle(_ id: ObjectIdentifier, result: Result<Void, Error>) {
        guard let current = active, current.id == id else { return }
        active = nil
        current.player.delegate = nil
        current.player.stop()
        current.continuation.resume(with: result)
    }
}

struct SampleReader: View {
    let book: CottageSample
    var store: LibraryStore? = nil
    var onBrowse: (() -> Void)? = nil
    var onCreateSameTopic: ((String) -> Void)? = nil

    var autoplay = false
    var entryMode: SampleReadingMode?
    var prepareVoice = false
    var speechPin = ""
    @State private var plan: StoryVoicePlan?
    @State private var preparing = false
    @State private var pending = 0
    @State private var attempt = 0
    @State private var playedOpening = false
    private var customVoice: Bool { book.personalHero?.bailianVoice != nil }
    private var speed: Float { tellingStyle == "慢速" ? 0.85 : (tellingStyle == "轻快" ? 1.12 : 1) }

    @ViewBuilder private var voiceProgress: some View {
        if customVoice && pending > 0 {
            VStack(alignment: .leading) {
                if preparing {
                    ProgressView("故事童声 · 还差 " + String(pending) + " 页",
                                 value: Double(book.lines.count - pending), total: Double(book.lines.count))
                } else {
                    Text("还有 " + String(pending) + " 页待配音，缺页用本机朗读。")
                    if prepareVoice {
                        Button("重试未完成的页面") { attempt += 1 }
                    } else {
                        Text("请家长从「宝贝当主角」进入补齐。")
                    }
                }
            }.font(.footnote)
        }
    }

    @MainActor private func preparePages() async {
        guard let profile = readerProfile, let plan, let version = plan.version, prepareVoice, customVoice else { return }
        preparing = true
        defer { preparing = false }
        let prefs = ReadAlongLocalPreferences(profile: profile)
        var failures = 0
        let first = page..<min(page + 3, book.lines.count)
        let missing = plan.missing
        if autoplay && !started && !missing.contains(where: { first.contains($0) }) {
            started = true
            play()
        }
        let ordered = missing.filter { first.contains($0) } + missing.filter { !first.contains($0) }
        for index in ordered {
            guard !Task.isCancelled, profile == store?.family?.profileID,
                  prefs.personalization(for: book.originalID) == book.personalHero else { return }
            if plan.audio(index) != nil { continue }
            do {
                let data = try await FamilyVoiceClient.shared.personalSpeech(plan.lines[index], pin: speechPin, version: version)
                try Task.checkCancellation()
                guard profile == store?.family?.profileID,
                      prefs.personalization(for: book.originalID) == book.personalHero else { return }
                let player = try AVAudioPlayer(data: data)
                guard player.duration > 0.3, player.prepareToPlay() else { throw CocoaError(.fileReadCorruptFile) }
                var folder = plan.folder
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try folder.setResourceValues(values)
                try data.write(to: plan.cache(index), options: [.atomic, .completeFileProtection])
                failures = 0
                pending = plan.missing.count
            } catch {
                if Task.isCancelled { return }
                failures += 1
                if failures >= 2 { break }
            }
            if autoplay && !started && !plan.missing.contains(where: { $0 >= page && $0 < page + 3 }) {
                started = true
                play()
            }
        }
    }
    @State private var started = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var ambienceEngine = BedtimeAmbienceEngine()
    @State private var page = 0
    @State private var audioPlayer = SampleAudioPlayer()
    @State private var speaker = DevicePageNarrator()
    @State private var playback: Task<Void, Never>?
    @State private var playingRecordedAudio = false
    @State private var paused = false
    @State private var errorText: String?
    @State private var finished = false
    @State private var pauseOnQuestion = false
    @State private var waiting = false
    @State private var sfxEngine = StoryPageSFXEngine()
    @State private var lastSfxPage: Int? = nil
    @State private var readingMode: SampleReadingMode = .listen
    @State private var nightMode = SampleReaderDefaults.isDefaultNightReading()
    @State private var gentleMotionEnabled = true
    @State private var readerProfile: UUID?
    @Environment(\.scenePhase) private var scenePhase
    @State private var bookmark = FamilyBookmark()
    @State private var useRecording = false
    @State private var tellingStyle = "自然"
    @State private var awardedCompletion = false
    @State private var reward: ReadingReward?
    @State private var starSheet: ReadingReward?
    @State private var showingOurTime = false
    private var offersOurTime: Bool {
        book.hasTenMinutes && isLastPage && (finished || bookmark.complete) && playback == nil
    }
    private var inviteCountPage: Int { max(0, book.lines.count - 2) }

    private var pageSFXKind: StoryPageSFXEngine.Kind {
        switch book.originalID {
        case "brush", "school", "pacifier": return .pop
        case "shot", "trip", "share": return .whoosh
        default: return .chime
        }
    }

    @State private var showingSettings = false
    @State private var prefersSimple = true
    private var simple: Bool { prefersSimple && book.offersSimpleEdition }

    private var pageText: String {
        guard book.lines.indices.contains(page) else { return "" }
        let line = book.readerLine(page, simple: simple)
        guard readingMode == .parentRead else { return line }
        return line.replacingOccurrences(of: "”“", with: "”\n“")
    }

    private var showsStarLine: Bool {
        guard readingMode == .parentRead, !book.refrain.isEmpty else { return false }
        if book.hasTenMinutes { return page == inviteCountPage }
        if pageText.contains(book.refrain) { return true }
        let core = book.refrain.trimmingCharacters(in: CharacterSet(charactersIn: "！!。，,？?—"))
        return !core.isEmpty && pageText.contains(core)
    }

    @ViewBuilder private var starBanner: some View {
        if let reward, isLastPage, !isPlaying {
            Button {
                starSheet = reward
            } label: {
                HStack {
                    Image(systemName: "star.fill").foregroundStyle(activeTheme.star)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("故事星 +1 · 共 " + String(reward.count) + " 颗").font(.subheadline.bold())
                        Text(reward.hint).font(.caption)
                    }
                    Spacer()
                    Label("去换装", systemImage: "tshirt.fill").font(.subheadline.bold())
                }.padding(10).background(activeTheme.secondarySurface, in: RoundedRectangle(cornerRadius: 16))
            }.buttonStyle(.plain)
        }
    }

    private var activeTheme: SproutTheme { nightMode ? .bedtime : .day }
    private var isPlaying: Bool { playback != nil && !paused }
    private var isLastPage: Bool { !book.lines.isEmpty && page == book.lines.count - 1 }

    private var primaryControlTitle: String {
        if isPlaying { return playingRecordedAudio ? "暂停朗读" : "停止朗读" }
        if paused || waiting { return "继续听" }
        if finished { return "再听一次" }
        return page == 0 ? "听完整本" : "从本页听"
    }

    private var primaryControlSymbol: String {
        if isPlaying { return playingRecordedAudio ? "pause.fill" : "stop.fill" }
        return "play.fill"
    }

    private func storyPage(imageHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if readingMode.effective == .listen { voiceProgress }
            SampleIllustrationView(path: book.image(page, mode: readingMode), animate: gentleMotionEnabled)
                .frame(maxWidth: .infinity, maxHeight: imageHeight)
                .accessibilityHidden(true)
            if let friend = book.storyFriend, book.partnerPages.contains(page),
               let item = CottageItem.all.first(where: { $0.id == friend }) {
                HStack {
                    sampleArt("Cottage/" + friend + ".png").frame(width: 46, height: 46)
                    Text(item.name + "来啦").font(.subheadline.bold())
                }
            }
            if showsStarLine && !book.hasTenMinutes {
                Text("🌟 宝贝接话 · \(book.refrain)")
                    .font(.subheadline.bold())
                    .foregroundStyle(SproutTheme.hex(0x28251C))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(activeTheme.homeAction, in: Capsule())
                    .accessibilityLabel("宝贝接话，\(book.refrain)")
            }
            if book.lines.indices.contains(page) {
                Text(pageText)
                    .font(readingMode == .parentRead ? .title2.weight(.medium) : .title3)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if readingMode == .parentRead && book.hasTenMinutes && page == inviteCountPage {
                Label("停一停，把“三”留给宝贝",
                      systemImage: "person.2.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(activeTheme.secondary)
            }
            if let question = book.question(page, mode: readingMode) {
                Label(question, systemImage: "sparkles")
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(activeTheme.secondarySurface, in: RoundedRectangle(cornerRadius: 16))
            }
            if isLastPage && (finished || bookmark.complete) && !isPlaying {
                completionCard
            }
            if let errorText { Text(errorText).font(.footnote) }
        }
        .frame(maxWidth: 650, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(spacing: 8) {
            topBar
            ProgressView(value: Double(page + 1), total: Double(max(1, book.lines.count)))
            if ambienceEngine.isSleepTailActive { sleepTailBanner }
            GeometryReader { area in
                ViewThatFits(in: .vertical) {
                    storyPage(imageHeight: area.size.height * 0.65)
                    storyPage(imageHeight: area.size.height * 0.42)
                    ScrollView {
                        storyPage(imageHeight: max(150, area.size.height * 0.5))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(page)
            }
            if isLastPage && reward != nil && !isPlaying { starBanner }
            bottomBar
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(activeTheme.background.ignoresSafeArea())
        .foregroundStyle(activeTheme.ink)
        .tint(activeTheme.accent)
        .fontDesign(.rounded)
        .environment(\.sproutTheme, activeTheme)
        .preferredColorScheme(activeTheme.scheme)
        .onAppear {
            if readerProfile == nil { readingMode = (entryMode ?? book.preferredMode).effective }
            readerProfile = store?.family?.profileID
            useRecording = book.hasRecordedAudio || customVoice
            if let readerProfile {
                let voicePlan = StoryVoicePlan(book, profile: readerProfile)
                plan = voicePlan
                pending = voicePlan.missing.count
                tellingStyle = ReadAlongLocalPreferences(profile: readerProfile).preferredPace
            }
            if let readerProfile,
               let saved = ReadAlongLocalPreferences(profile: readerProfile).familyBookmarks[book.id],
               !saved.complete, book.lines.indices.contains(saved.page) {
                bookmark = saved
                page = saved.page
                if entryMode == nil, !prepareVoice,
                   let raw = saved.lastMode, let last = SampleReadingMode(rawValue: raw)?.effective,
                   last != .parentRead || !autoplay {
                    readingMode = last
                }
            }
        }
        .task(id: attempt) {
            await preparePages()
            if !Task.isCancelled && autoplay && !started && readingMode != .parentRead {
                started = true
                play()
            }
        }
        .sheet(isPresented: $showingSettings) {
            readerSettings
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingOurTime) {
            FamilyTimeView(theme: activeTheme)
        }
        .sheet(item: $starSheet) { item in
            if let store, store.family?.profileID == item.profile {
                StoryStarSheet(reward: item, store: store)
            }
        }
        .onChange(of: store?.family?.profileID) { dismiss() }
        .onChange(of: page) {
            if !finished { savePage(qualified: false) }
            if readingMode != .parentRead, book.question(page, mode: readingMode) != nil, lastSfxPage != page {
                lastSfxPage = page
                sfxEngine.play(pageSFXKind, quiet: nightMode)
            }
        }
        .task(id: "\(page)-\(readingMode.rawValue)-\(scenePhase)") {
            guard readingMode == .parentRead, scenePhase == .active else { return }
            let startPage = page
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, startPage == page, scenePhase == .active else { return }
            savePage(qualified: true)
            if isLastPage { finished = true }
        }

        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { note in
            if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                if isPlaying && playingRecordedAudio && audioPlayer.isActive {
                    audioPlayer.pause()
                    paused = true
                } else if playback != nil {
                    stopNarration()
                }
                ambienceEngine.stop()
                sfxEngine.stop()
            }
        }
        .onDisappear {
            stopNarration()
            ambienceEngine.stop()
            sfxEngine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button("关闭") {
                stopNarration()
                ambienceEngine.stop()
                sfxEngine.stop()
                dismiss()
            }.frame(minHeight: 44)
            Text(book.title)
                .font(.headline).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(page + 1) / \(book.lines.count)")
                .font(.subheadline.bold()).monospacedDigit().fixedSize()
            Button {
                if playback != nil { stopNarration() }
                showingSettings = true
            } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
            }
            .accessibilityLabel("阅读设置")
        }
    }

    private var readerSettings: some View {
        VStack(spacing: 12) {
            HStack {
                Text("阅读设置").font(.headline)
                Spacer()
                Button("完成") { showingSettings = false }.frame(minHeight: 44)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if book.offersSimpleEdition {
                        Picker("故事版本", selection: $prefersSimple) {
                            Text("简短版").tag(true)
                            Text("原版").tag(false)
                        }.pickerStyle(.segmented)
                    }
                    controlsStrip
                    if readingMode != .parentRead {
                        Picker("本书语速", selection: $tellingStyle) {
                            ForEach(["慢速", "自然", "轻快"], id: \.self) { Text($0) }
                        }.pickerStyle(.segmented)
                        Toggle("提问页自动停一停", isOn: $pauseOnQuestion)
                    }
                    HStack {
                        Button {
                            nightMode.toggle()
                        } label: {
                            Label(nightMode ? "护眼夜读" : "日间纸感",
                                  systemImage: nightMode ? "moon.stars.fill" : "sun.max.fill")
                                .font(.caption.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(activeTheme.secondarySurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(nightMode ? "切回日间纸感" : "开启护眼夜读")
                        if simple {
                            Text("简短版使用本机朗读").font(.footnote)
                        } else if book.hasRecordedAudio || customVoice {
                            Menu {
                                Button(customVoice ? "专属童声" : "云夏朗读") { useRecording = true }
                                Button("本机朗读") { useRecording = false }
                            } label: {
                                Label(useRecording ? (customVoice ? "专属童声" : "云夏朗读") : "本机朗读", systemImage: "waveform")
                                    .font(.caption.bold())
                            }.disabled(playback != nil)
                        } else {
                            Text("本机朗读").font(.caption.bold()).foregroundStyle(activeTheme.secondary)
                        }
                    }
                }
            }
        }
        .padding()
        .background(activeTheme.background.ignoresSafeArea())
        .foregroundStyle(activeTheme.ink)
        .tint(activeTheme.accent)
    }

    private var controlsStrip: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(SampleReadingMode.selectableModes) { mode in
                        let selected = readingMode.effective == mode
                        Button {
                            guard readingMode.effective != mode else { return }
                            stopNarration()
                            readingMode = mode
                            savePage(qualified: false)
                            if mode != .parentRead { showingSettings = false; play() }
                        } label: {
                            Text(mode.title)
                                .font(.subheadline.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .foregroundStyle(selected ? SproutTheme.hex(0x28251C) : activeTheme.ink)
                                .background(selected ? activeTheme.green : .clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(activeTheme.secondarySurface, in: Capsule())
                .layoutPriority(1)

                Spacer(minLength: 4)

                Button {
                    gentleMotionEnabled.toggle()
                } label: {
                    Label(gentleMotionEnabled && !reduceMotion ? "微动效" : "静态图",
                          systemImage: gentleMotionEnabled && !reduceMotion ? "sparkles" : "photo")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .foregroundStyle(activeTheme.ink)
                        .background(activeTheme.secondarySurface, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(reduceMotion)
                .opacity(reduceMotion ? 0.5 : 1)
                .accessibilityLabel(gentleMotionEnabled ? "关闭插画微动效" : "开启插画微动效")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("氛围音")
                        .font(.caption.bold())
                        .foregroundStyle(activeTheme.secondary)
                    ForEach(SampleAmbienceMode.allCases) { item in
                        let selected = ambienceEngine.mode == item
                        Button {
                            ambienceEngine.setMode(item)
                        } label: {
                            Label(item.shortTitle, systemImage: item.symbolName)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .foregroundStyle(selected ? SproutTheme.hex(0x28251C) : activeTheme.ink)
                                .background(selected ? activeTheme.homeAction : activeTheme.secondarySurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.title)
                    }
                }
            }
        }
    }

    private var sleepTailBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "moon.zzz.fill")
                .foregroundStyle(activeTheme.accent)
            Text("哄睡氛围音续播 · 剩余 \(BedtimeAmbienceEngine.formattedCountdown(ambienceEngine.sleepTailRemaining))")
                .font(.caption.bold())
                .monospacedDigit()
            Spacer(minLength: 4)
            Button("立即停止") {
                ambienceEngine.stop()
            }
            .font(.caption.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(activeTheme.secondarySurface, in: Capsule())
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .modifier(SproutCard(radius: 16))
    }

    private var completionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if book.hasTenMinutes {
                Text("今晚，也留十分钟给彼此吧。").font(.headline)
                Text("放下手机，让宝贝决定这十分钟怎么过。中途有事，就让沙漏躺下来等一等。")
                    .font(.subheadline)
            }
            if nightMode {
                Label("故事讲完了，晚安好梦。", systemImage: "moon.stars")
                    .font(.subheadline).foregroundStyle(activeTheme.secondary)
            } else {
                if reward == nil, let readerProfile {
                    let activity = ReadAlongLocalPreferences(profile: readerProfile).activity
                    let today = Calendar.current.startOfDay(for: Date())
                    let already = activity.completions?[SampleCompletionRecorder.bookID(for: book.id)]?.contains(today) == true
                    Text((activity.perDay?[today] ?? 0) >= 3 ? "今天已攒满 3 颗星，明天再来吧。" :
                        (already ? "这本今天已经读完啦，明天还能再得星。" : "多读几页吧，读满九成并读完末页就能得星。"))
                        .font(.footnote)
                }
                if !book.hasTenMinutes {
                    Text("故事里的小约定").font(.headline)
                    Text(book.guide.invitation)
                }
                HStack {
                    Button("再听一次") { replayFromStart() }.frame(maxWidth: .infinity, minHeight: 44)
                    Button(onBrowse == nil ? "返回" : "选另一个故事") {
                        onBrowse?()
                        dismiss()
                    }.frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.bordered)
            }
            if let onCreateSameTopic, !nightMode {
                Button {
                    stopNarration()
                    ambienceEngine.stop()
                    sfxEngine.stop()
                    dismiss()
                    onCreateSameTopic(book.id)
                } label: {
                    Label("让宝贝当主角 · 定制同主题绘本", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(ReadAlongJelly(tone: .honey))
            }
        }
        .padding(14)
        .modifier(SproutCard(radius: 20))
    }

    @ViewBuilder
    private var bottomBar: some View {
        HStack {
            Button { move(-1) } label: {
                Image(systemName: "backward.end.fill").frame(width: 44, height: 52)
            }.disabled(page == 0).accessibilityLabel("上一页")

            if readingMode == .parentRead {
                Button {
                    if isLastPage {
                        page = 0
                        finished = false
                    } else {
                        move(1)
                    }
                } label: {
                    Label(isLastPage ? "从第一页重读" : "翻到下一页",
                          systemImage: isLastPage ? "arrow.counterclockwise" : "book.pages.fill")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(ReadAlongJelly(tone: .green))
            } else {
                Button {
                    if playback != nil {
                        if paused {
                            if audioPlayer.resume() {
                                paused = false
                            } else {
                                play()
                            }
                        } else if playingRecordedAudio && audioPlayer.isActive {
                            audioPlayer.pause()
                            paused = true
                        } else {
                            stopNarration()
                        }
                    } else {
                        ambienceEngine.cancelSleepTailKeepPlaying()
                        if finished { page = 0 }
                        else if waiting { page += 1 }
                        play()
                    }
                } label: {
                    Label(primaryControlTitle, systemImage: primaryControlSymbol)
                        .frame(maxWidth: .infinity)
                }.buttonStyle(ReadAlongJelly(tone: .honey))
            }

            Button { move(1) } label: {
                Image(systemName: "forward.end.fill").frame(width: 44, height: 52)
            }.disabled(page + 1 >= book.lines.count).accessibilityLabel("下一页")
        }
        if offersOurTime {
            Button {
                ambienceEngine.stop()
                sfxEngine.stop()
                showingOurTime = true
            } label: {
                Label("开启我们的十分钟", systemImage: "hourglass")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 46)
                    .background(activeTheme.selectionSurface, in: Capsule())
            }.buttonStyle(.plain)
        } else if readingMode != .parentRead {
            Button("只听这一页") {
                ambienceEngine.cancelSleepTailKeepPlaying()
                play(single: true)
            }.frame(minHeight: 44)
        }
    }

    private func savePage(qualified: Bool) {
        guard let readerProfile, store?.family?.profileID == readerProfile else { return }
        let prefs = ReadAlongLocalPreferences(profile: readerProfile)
        if bookmark.complete && page != bookmark.page {
            reward = nil
            awardedCompletion = false
        }
        bookmark.lastMode = readingMode.effective.rawValue
        bookmark.visit(page, count: book.lines.count, qualified: qualified)
        prefs.familyBookmarks[book.id] = bookmark
        if bookmark.complete && qualified { recordCompletionIfNeeded() }
    }

    private func recordCompletionIfNeeded() {
        guard !awardedCompletion, bookmark.complete else { return }
        awardedCompletion = true
        if let profile = store?.family?.profileID {
            let prefs = ReadAlongLocalPreferences(profile: profile)
            let awarded = SampleCompletionRecorder.recordCompletion(
                sampleID: book.id,
                title: book.personalHero == nil ? book.title : book.topic + " · 专属版",
                profile: profile,
                quiet: nightMode
            )
            if awarded {
                reward = ReadingReward(profile: profile, count: prefs.activity.starCount)
                if !nightMode { SproutFeedback.shared.play(.star, theme: activeTheme) }
            }
        }
    }

    private func handleStoryFinished() async {
        if bookmark.complete, let readerProfile, store?.family?.profileID == readerProfile {
            let prefs = ReadAlongLocalPreferences(profile: readerProfile)
            let ending = prefs.greeting(book.id, opening: false)
            let useCustom = FileManager.default.fileExists(atPath: ending.path)
            if useCustom || (nightMode && prefs.permitsLocalEnding(for: book.id) && FileManager.default.fileExists(atPath: prefs.goodnightFile.path)) {
                playingRecordedAudio = true
                try? await audioPlayer.play(url: useCustom ? ending : prefs.goodnightFile)
                guard !Task.isCancelled else { return }
            }
        }
        finished = true
        if ambienceEngine.mode != .off || nightMode {
            ambienceEngine.beginSleepTail(fallbackMode: .breeze)
        }
    }

    private func replayFromStart() {
        playedOpening = false
        lastSfxPage = nil
        ambienceEngine.cancelSleepTailKeepPlaying()
        if readingMode == .parentRead { readingMode = .listen }
        page = 0
        finished = false
        play()
    }

    private func stopNarration() {
        playback?.cancel()
        playback = nil
        paused = false
        playingRecordedAudio = false
        audioPlayer.stop()
        speaker.stop()
        waiting = false
        finished = false
        errorText = nil
    }

    private func move(_ offset: Int) {
        guard book.lines.indices.contains(page + offset) else { return }
        let resume = readingMode != .parentRead && playback != nil && !paused
        ambienceEngine.cancelSleepTailKeepPlaying()
        stopNarration()
        page += offset
        if resume { play() }
    }

    private func playPage(at index: Int, voice: String?, rate: inout Float, total: Int) async throws {
        if !simple, readingMode.effective == .listen, useRecording, let audioURL = plan?.audio(index) ?? book.audioURL(for: index) {
            playingRecordedAudio = true
            do {
                try await audioPlayer.play(url: audioURL, speed: speed)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                audioPlayer.stop()
                if let plan, audioURL == plan.cache(index) {
                    try? FileManager.default.removeItem(at: audioURL)
                    pending = plan.missing.count
                }
                playingRecordedAudio = false
            }
        } else {
            playingRecordedAudio = false
        }
        try Task.checkCancellation()
        let line = simple ? book.readerLine(index, simple: true) : (plan?.lines[index] ?? book.readerLine(index, simple: false))
        let start = ProcessInfo.processInfo.systemUptime
        try await speaker.speak(line, language: "zh-CN", voiceID: voice, rate: rate)
        try Task.checkCancellation()
        guard tellingStyle == "自然" else { return }
        rate = CottageSample.nextRate(rate, elapsed: ProcessInfo.processInfo.systemUptime - start,
                                      spoken: line.count, total: total)
    }

    private func play(single: Bool = false) {
        guard readingMode != .parentRead else { return }
        started = true
        stopNarration()
        if !single, page == 0, lastSfxPage != 0 {
            lastSfxPage = 0
            sfxEngine.play(.chime, quiet: nightMode)
        }
        playback = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    playback = nil
                    paused = false
                    playingRecordedAudio = false
                }
            }
            do {
                if !single, page == 0, !playedOpening, let readerProfile,
                   store?.family?.profileID == readerProfile {
                    let opening = ReadAlongLocalPreferences(profile: readerProfile).greeting(book.id, opening: true)
                    if FileManager.default.fileExists(atPath: opening.path) {
                        playedOpening = true
                        playingRecordedAudio = true
                        try? await audioPlayer.play(url: opening)
                        try Task.checkCancellation()
                    }
                }
                let voice = ReadAlongDeviceAudio.temporaryVoice(locale: "zh-CN")
                var rate: Float = tellingStyle == "慢速" ? 0.35 : (tellingStyle == "轻快" ? 0.45 : 0.39)
                let total = simple ? book.lines.indices.reduce(0) { $0 + book.simpleLine($1).count } : (plan?.lines ?? book.lines).joined().count
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(100))
                    try await playPage(at: page, voice: voice, rate: &rate, total: total)
                    try Task.checkCancellation()
                    savePage(qualified: true)
                    if single { return }
                    if page + 1 == book.lines.count {
                        await handleStoryFinished()
                        return
                    }
                    if pauseOnQuestion && book.question(page, mode: readingMode) != nil { waiting = true; return }
                    // Leave space for the child to call out “三” before turning the page.
                    let inviteCount = book.hasTenMinutes && page == inviteCountPage
                    try await Task.sleep(for: .milliseconds(inviteCount ? 2200 : 550))
                    page += 1
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { errorText = "本机朗读不可用，请检查普通话音色。仍可手动翻页。" }
            }
        }
    }
}

struct StoryIdeaPicker: View {
    let topic: String
    let english: Bool
    @Binding var index: Int

    var body: some View {
        Group {
            if let scenario = FamilyScenario.all.first(where: { $0.id == topic }) {
                let choices = scenario.ideas
                VStack(alignment: .leading, spacing: 8) {
                    Text("想听哪一种故事？").font(.headline)
                    ForEach(choices.indices, id: \.self) { i in
                        Button { index = i } label: {
                            HStack {
                                Image(systemName: i == index ? "checkmark.circle.fill" : "circle")
                                Text(english ? choices[i].en : choices[i].zh)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .accessibilityAddTraits(index == i ? .isSelected : [])
                    }
                }.padding(12).modifier(SproutCard())
            }
        }.onChange(of: topic) { index = 0 }
    }
}

struct StoryOutlineSummary: View {
    let pages: [String]
    var body: some View {
        if !pages.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach([0, pages.count / 2, pages.count - 1], id: \.self) { i in
                    Text(i == 0 ? "故事开始" : (i == pages.count - 1 ? "结尾" : "转折"))
                        .font(.caption.bold()).foregroundStyle(SproutTheme.day.accent)
                    Text(pages[i]).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).modifier(SproutCard())
        }
    }
}

struct StoryHookHighlightCard: View {
    let parentHook: String?
    let refrain: String?

    private var trimmedHook: String? {
        guard let value = parentHook?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    private var trimmedRefrain: String? {
        guard let value = refrain?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    var body: some View {
        if trimmedHook != nil || trimmedRefrain != nil {
            VStack(alignment: .leading, spacing: 10) {
                Label("今晚共读看点", systemImage: "sparkles")
                    .font(.caption.bold())
                    .foregroundStyle(SproutTheme.day.accent)
                if let hook = trimmedHook {
                    Text(hook)
                        .font(.subheadline)
                        .foregroundStyle(SproutTheme.day.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let refrain = trimmedRefrain {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("全书互动口号")
                            .font(.caption2.bold())
                            .foregroundStyle(SproutTheme.day.secondary)
                        Label(refrain, systemImage: "quote.bubble.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SproutTheme.day.accent)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(SproutTheme.day.mint, in: Capsule())
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(SproutTheme.day.cream.opacity(0.65), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(SproutTheme.day.outline)
            )
            .accessibilityElement(children: .combine)
        }
    }
}
