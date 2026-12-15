import SwiftUI

private struct CastRole: Equatable, Identifiable {
    let id = UUID()
    var name: String
    var revision = ""

    var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
}

private struct BookCast: Equatable {
    var narrator = ""
    var usesRoles = false
    var roles: [CastRole] = []
    var assignedRoles: [Int: UUID] = [:]

    /// Returns 1-based page overrides. A nil result means the cast is incomplete.
    func overrides(pageCount: Int, active: Set<String>) -> [String: String]? {
        guard pageCount > 0, active.contains(narrator) else { return nil }
        guard usesRoles else { return [:] }
        let byID = Dictionary(uniqueKeysWithValues: roles.map { ($0.id, $0) })
        let allAssignedRoleIDs = Set(assignedRoles.values)
        guard !roles.isEmpty, allAssignedRoleIDs == Set(byID.keys),
              !assignedRoles.isEmpty, assignedRoles.count < pageCount,
              roles.allSatisfy({ !$0.title.isEmpty && active.contains($0.revision) }),
              Set([narrator] + roles.map(\.revision)).count > 1 else { return nil }
        var overrides: [String: String] = [:]
        for (index, id) in assignedRoles {
            guard (0..<pageCount).contains(index), let role = byID[id] else { return nil }
            overrides[String(index + 1)] = role.revision
        }
        return overrides
    }
}

struct BookAudioSetup: View {
    let book: VoiceBook
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var cast = BookCast()
    @State private var approved = false
    @State private var requestedCast: BookCast?
    @State private var grants: [CastGrant] = []
    @State private var workingOnGrants = false
    @State private var submitting = false
    @State private var submission: Task<Void, Never>?
    @State private var pending: [String: String]?
    @State private var pendingFinished = false
    @State private var ready = false
    @State private var cachePreparation: Task<Void, Never>?
    @State private var problem: String?

    private var canEditCast: Bool {
        client.connected && client.isParentSession && pending == nil && !client.activeVoices.isEmpty
    }

    var body: some View {
        #if DEBUG
        if ProductScope.current.localPreview {
            PreviewVoices(book: book)
        } else {
            serviceView
        }
        #else
        serviceView
        #endif
    }

    private var serviceView: some View {
        Form {
            if canEditCast {
                castingControls
            }
            reviewPages
            if !client.connected {
                Section { NavigationLink("连接私有家庭服务") { FamilyVoiceView() } }
            } else if !client.isParentSession {
                Text("请使用本家庭已核验的家长账号确认绘本版本。")
            } else if let job = pending?["job"] {
                VoiceJobView(jobID: job) { update in
                    if update.status == "succeeded", let edition = pending?["edition"] {
                        publish(edition)
                    } else {
                        pendingFinished = true
                        if update.status == "failed" {
                            problem = "家庭音色暂不可用，可在共读页使用设备朗读。"
                        }
                    }
                }
                Button("返回声音选择") {
                    if pendingFinished { client.setPending(nil, book: book) }
                    pending = nil
                    pendingFinished = false
                }
            } else {
                if book.isTemplate {
                    Text(book.versionID == ReadAlongBook.trialVersion
                         ? "这本书首次制作使用 1 次指定书配音体验，不占 AI 绘本名额。重下已有版本免费。"
                         : "其他内置书制作家庭版需要买断。重下已有版本免费。")
                }
                submissionControls
            }
            if submitting { ProgressView() }
            if cachePreparation != nil { ProgressView("正在保存完整有声版") }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .navigationTitle("家长生成有声版")
        .onChange(of: cast) {
            approved = false
            requestedCast = nil
            grants = []
        }
        .onDisappear { submission?.cancel(); cachePreparation?.cancel() }
        .task(id: "\(client.generation)|\(client.connected)") {
            cachePreparation?.cancel()
            cachePreparation = nil
            pending = nil
            pendingFinished = false
            approved = false
            requestedCast = nil
            grants = []
            cast = BookCast()
            ready = false
            problem = nil
            guard client.connected else { return }
            do {
                try await client.refresh()
                if let preferred = book.preferredVoiceID,
                   let voice = client.activeVoices.first(where: { $0.id == preferred || $0.voiceRevisionId == preferred }) {
                    cast.narrator = voice.voiceRevisionId
                }
                pending = client.pending(for: book)
                ready = !(try await client.narrations(for: book)).isEmpty
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }

    private var castingControls: some View {
        Section {
            voicePicker("旁白音色", selection: $cast.narrator)
            if book.pages.count > 1 && (client.activeVoices.count >= 2 || cast.usesRoles) {
                Toggle("为角色单独配音", isOn: $cast.usesRoles)
            }
            if cast.usesRoles {
                ForEach(cast.roles) { role in
                    TextField("角色名称", text: roleSetting(\.name, for: role, limit: 24))
                    voicePicker(role.title.isEmpty ? "角色音色" : role.title + "音色",
                                selection: roleSetting(\.revision, for: role))
                    Button("移除\(role.title.isEmpty ? "角色" : role.title)", role: .destructive) {
                        removeRole(role.id)
                    }
                }
                if cast.roles.count < min(4, book.pages.count - 1) {
                    Button("添加角色", systemImage: "person.badge.plus") {
                        let names = ["主角", "伙伴", "来客", "配角"]
                        let occupied = Set(cast.roles.map(\.title))
                        cast.roles.append(CastRole(name: names.first { !occupied.contains($0) } ?? "新角色"))
                    }
                }
            }
        } header: {
            Text("选择声音")
        } footer: {
            Text("这里只显示成年授权人本人启用的家庭音色。多角色有声版的每个音色都需持续有效，其中一个撤权后整版停播。")
        }
        .disabled(submitting || workingOnGrants)
    }

    private func voicePicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("请选择").tag("")
            ForEach(client.activeVoices) { voice in
                Text(voice.label).tag(voice.voiceRevisionId)
            }
            if !selection.wrappedValue.isEmpty,
               !client.activeVoices.contains(where: { $0.voiceRevisionId == selection.wrappedValue }) {
                Text("当前音色不可用").tag(selection.wrappedValue)
            }
        }
    }

    private var reviewPages: some View {
        Section {
            Text(book.title).font(.headline)
            ForEach(Array(book.pages.enumerated()), id: \.offset) { page, text in
                VStack(alignment: .leading, spacing: 8) {
                    Text("第 \(page + 1) 页").font(.caption).foregroundStyle(.secondary)
                    Text(text)
                    if canEditCast && cast.usesRoles {
                        Picker("朗读角色", selection: pageRole(page)) {
                            Text("旁白").tag(nil as UUID?)
                            ForEach(cast.roles) { role in
                                Text(role.title.isEmpty ? "未命名角色" : role.title).tag(Optional(role.id))
                            }
                        }
                        .pickerStyle(.menu)
                        Text(voiceLabel(page: page))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("审阅本次朗读")
        } footer: {
            if canEditCast && cast.usesRoles {
                Text("每页由一个角色朗读。旁白和每个角色都要分到至少一页，整本书需使用至少两种音色。")
            }
        }
        .disabled(submitting || workingOnGrants)
    }

    private var submissionControls: some View {
        Section {
            if ready { Label("可在共读页选择已有有声版", systemImage: "checkmark.circle") }
            if client.activeVoices.isEmpty {
                NavigationLink("先添加并启用家庭声音") { FamilyVoiceView() }
            } else {
                let validCast = cast.overrides(pageCount: book.pages.count, active: activeRevisions) != nil
                Toggle("我已逐页核对正文和朗读声音，同意将本次配置提交至私有家庭服务", isOn: $approved)
                    .disabled(!validCast || submitting || workingOnGrants)
                if cast.usesRoles {
                    Button(requestedCast == nil ? "请求声音本人确认" : "查询授权进度", systemImage: "person.badge.shield.checkmark") {
                        submission = Task { await requestGrants() }
                    }
                    .disabled(!validCast || !approved || submitting || workingOnGrants)
                    if workingOnGrants { ProgressView("正在查询角色用音授权") }
                    if requestedCast != nil {
                        ForEach(grants.sorted { $0.pageNo < $1.pageNo }) { grant in
                            LabeledContent("第 \(grant.pageNo) 页 · \(grant.label)", value: grant.statusLabel)
                        }
                        NavigationLink("查看我的角色用音授权") { CastGrantReviewView() }
                        if !grantsReady {
                            Text("声音本人需登录各自账号，在「家庭声音 → 我的角色用音授权」核对对应正文，再逐页同意。撤回后可改用其他音色。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                Button("生成有声版") {
                    submission = Task { await generate() }
                }
                .disabled(!validCast || !approved || submitting || workingOnGrants || (cast.usesRoles && !grantsReady))
            }
        } header: {
            Text("生成有声版")
        } footer: {
            Text("本地测试服务生成短音效，可验证每一页的播放与授权。")
        }
    }

    private var activeRevisions: Set<String> { Set(client.activeVoices.map(\.voiceRevisionId)) }

    private var grantsReady: Bool {
        guard requestedCast == cast, let overrides = cast.overrides(pageCount: book.pages.count, active: activeRevisions),
              grants.count == book.pages.count else { return false }
        return book.pages.indices.allSatisfy { index in
            let pageNo = index + 1
            let revision = overrides[String(pageNo)] ?? cast.narrator
            return grants.contains { $0.pageNo == pageNo && $0.voiceRevisionId == revision && $0.status == "approved" }
        }
    }

    private func requestGrants() async {
        guard cast.usesRoles, approved, !workingOnGrants, !submitting, client.isParentSession else { return }
        let reviewedCast = cast
        let generation = client.generation
        workingOnGrants = true
        problem = nil
        defer { workingOnGrants = false; submission = nil }
        do {
            try await client.refresh()
            guard generation == client.generation, reviewedCast == cast,
                  let overrides = reviewedCast.overrides(pageCount: book.pages.count, active: activeRevisions),
                  !overrides.isEmpty else {
                approved = false
                throw VoiceFailure("有音色已失效，请重新检查每一页的朗读声音。")
            }
            let version = try await client.approvedVersion(for: book)
            let result = try await client.requestCastGrants(version: version, narrator: reviewedCast.narrator, overrides: overrides)
            guard generation == client.generation, reviewedCast == cast else { return }
            grants = result
            requestedCast = reviewedCast
        } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    private func roleSetting(_ key: WritableKeyPath<CastRole, String>, for role: CastRole,
                             limit: Int? = nil) -> Binding<String> {
        Binding(get: {
            cast.roles.first { $0.id == role.id }?[keyPath: key] ?? ""
        }, set: { value in
            guard let index = cast.roles.firstIndex(where: { $0.id == role.id }) else { return }
            cast.roles[index][keyPath: key] = limit.map { String(value.prefix($0)) } ?? value
        })
    }

    private func pageRole(_ page: Int) -> Binding<UUID?> {
        Binding(get: { cast.assignedRoles[page] }, set: { cast.assignedRoles[page] = $0 })
    }

    private func voiceLabel(page: Int) -> String {
        let role = cast.roles.first { $0.id == cast.assignedRoles[page] }
        let revision = role?.revision ?? cast.narrator
        return client.activeVoices.first { $0.voiceRevisionId == revision }?.label ?? "未选择有效音色"
    }

    private func removeRole(_ id: UUID) {
        cast.roles.removeAll { $0.id == id }
        cast.assignedRoles = cast.assignedRoles.filter { $0.value != id }
    }

    private func generate() async {
        guard !submitting, !workingOnGrants, approved, client.isParentSession,
              !cast.usesRoles || grantsReady else { return }
        let reviewedCast = cast
        let generation = client.generation
        submitting = true
        defer { submitting = false; submission = nil }
        do {
            problem = nil
            try await client.refresh()
            guard generation == client.generation, reviewedCast == cast,
                  let overrides = reviewedCast.overrides(pageCount: book.pages.count, active: activeRevisions) else {
                approved = false
                throw VoiceFailure("有音色已失效，请重新检查每一页的朗读声音。")
            }
            let version = try await client.approvedVersion(for: book)
            var request: [String: Any] = ["locale": book.locale, "voiceRevisionId": reviewedCast.narrator]
            if !overrides.isEmpty { request["pageVoiceRevisionIds"] = overrides }
            let result = try await client.object("/versions/" + version + "/editions", "POST", request)
            let edition = try voiceField("editionId", in: result)
            if result["status"] as? String == "ready" {
                publish(edition)
            } else {
                let ids = ["edition": edition, "job": try voiceField("jobId", in: result)]
                client.setPending(ids, book: book)
                pendingFinished = false
                pending = ids
            }
        } catch is CancellationError {} catch {
            if reviewedCast.usesRoles { grants = [] }
            problem = "家庭音色暂不可用，可在共读页使用设备朗读。\n" + error.localizedDescription
        }
    }

    private func publish(_ edition: String) {
        client.remember(edition: edition, book: book)
        client.setPending(nil, book: book)
        pending = nil
        pendingFinished = false
        approved = false
        ready = true
        cachePreparation?.cancel()
        let generation = client.generation
        cachePreparation = Task {
            defer { if generation == client.generation { cachePreparation = nil } }
            do {
                let editions = try await client.narrations(for: book)
                guard let narration = editions.first(where: { $0.editionId == edition }) else {
                    throw VoiceFailure("家庭服务未能确认刚生成的有声版。")
                }
                try await client.prepareCachedEdition(narration, for: book)
            } catch is CancellationError {
            } catch {
                if generation == client.generation && !Task.isCancelled {
                    problem = "未能把有声版保存到本机，可在共读页使用设备朗读。\n" + error.localizedDescription
                }
            }
        }
    }
}


struct CastGrantReviewView: View {
    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @State private var grants: [CastGrant] = []
    @State private var selectedGrant: CastGrant?
    @State private var latestLoad: UUID?
    @State private var loading = false
    @State private var saving = false
    @State private var problem: String?

    var body: some View {
        List {
            if !client.connected || !client.canManageVoices {
                Text("请使用本人已核验的成年账号连接家庭服务。")
            } else if grants.isEmpty && !loading && problem == nil {
                Text("你的声音暂时没有角色用音请求。")
            }
            ForEach(grants) { grant in
                Section(grant.title ?? "绘本") {
                    Text("第 \(grant.pageNo) 页 · \(grant.label)")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let text = grant.text { Text(text) }
                    Label(grant.statusLabel, systemImage: grant.status == "approved" ? "checkmark.seal" : "person.crop.circle")
                    if grant.status == "pending" || grant.status == "approved" {
                        Button(grant.status == "pending" ? "处理这项请求" : "撤回此页用音授权",
                               role: grant.status == "approved" ? .destructive : nil) {
                            selectedGrant = grant
                        }
                        .disabled(saving || (grant.status == "pending" && (grant.title == nil || grant.text == nil)))
                    }
                }
            }
            if loading || saving { ProgressView() }
            if let problem { Text(problem).foregroundStyle(.red) }
            if client.connected && client.canManageVoices {
                Button("刷新授权请求", systemImage: "arrow.clockwise") { Task { await reload() } }
                    .disabled(loading || saving)
            }
        }
        .navigationTitle("我的角色用音授权")
        .task(id: "\(client.generation)|\(phase == .active)") {
            grants = []
            selectedGrant = nil
            if phase == .active { await reload() }
        }
        .confirmationDialog("确认这页的用音授权", isPresented: Binding(
            get: { selectedGrant != nil },
            set: { if !$0 { selectedGrant = nil } }
        ), presenting: selectedGrant) { grant in
            if grant.status == "pending" {
                Button("本人同意用于这一页") { respond(to: grant, approve: true) }
            }
            Button(grant.status == "pending" ? "拒绝这项请求" : "确认撤回", role: .destructive) {
                respond(to: grant, approve: false)
            }
            Button("暂不处理", role: .cancel) {}
        } message: { grant in
            Text(grant.status == "pending"
                 ? "同意后，你的声音可用于上面这一本书的当前版本和这一页，可随时撤回。"
                 : "撤回后，使用了这项授权的有声版将停止播放。")
        }
    }

    private func reload() async {
        guard client.connected, client.canManageVoices else { return }
        let request = UUID()
        latestLoad = request
        loading = true
        problem = nil
        defer { if latestLoad == request { loading = false } }
        do {
            let result = try await client.myCastGrants()
            if latestLoad == request { grants = result }
        } catch is CancellationError {} catch {
            if latestLoad == request { problem = error.localizedDescription }
        }
    }

    private func respond(to grant: CastGrant, approve: Bool) {
        let generation = client.generation
        guard client.connected, client.canManageVoices, !saving else { return }
        saving = true
        problem = nil
        Task {
            defer { saving = false }
            do {
                guard generation == client.generation else { return }
                try await client.respondToCastGrant(grant, approve: approve)
                await reload()
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
}
