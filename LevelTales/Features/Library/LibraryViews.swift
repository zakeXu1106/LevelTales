import SwiftUI

struct LibraryView: View {
    @ObservedObject private var client = FamilyVoiceClient.shared
    @ObservedObject var store: LibraryStore
    @State private var tab = 0
    @State private var category = "全部"
    private var selection: [LibraryBook] {
        let learning = ProductScope.current.learningEnabled
        let inventory = learning ? store.books : store.playableReadAlongBooks(signedIn: client.fullCatalogAccess)
        if tab == 1 {
            return inventory.filter { $0.shelvedAt != nil }
                .sorted { ($0.shelvedAt ?? .distantPast) < ($1.shelvedAt ?? .distantPast) }
        }
        return inventory.filter { book in
            learning ? book.featured && !book.isOriginalReadAlong : book.isOriginalReadAlong
        }
    }
    private var categories: [String] { ["全部"] + Set(selection.map(\.category)).sorted() }

    var body: some View {
        List {
            Section {
                Picker("书库", selection: $tab) {
                    Text("精选绘本").tag(0)
                    Text("家庭书架").tag(1)
                }
                .pickerStyle(.segmented)
                .onChange(of: tab) { category = "全部" }
                Picker("分类", selection: $category) {
                    ForEach(categories, id: \.self) { Text($0).tag($0) }
                }
            }
            if let scope = client.libraryScope, client.connected {
                NavigationLink {
                    OnlineLibraryView(store: store, scope: scope)
                } label: {
                    Label("在线授权目录与家庭云书架", systemImage: "books.vertical")
                }
            }
            if let message = store.message { Text(message).foregroundStyle(.red) }
            ForEach(selection.filter { category == "全部" || $0.category == category }, id: \.versionID) { book in
                NavigationLink {
                    LibraryDetailView(store: store, book: book)
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        StoryPageArtwork(profileID: store.family?.profileID, bookID: book.id,
                                         versionID: book.versionID, page: 0, fallbackStyle: book.art, isCover: true)
                        Text(book.title).font(.system(.title3, design: .serif, weight: .semibold))
                        Text("\(book.category) · \(book.languageLabel) · \(book.pages.count) 页").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 7)
                }
            }
            if selection.isEmpty {
                ContentUnavailableView("书架还空着", systemImage: "books.vertical", description: Text("从精选绘本的详情页加入第一本书。"))
            }
        }
        .navigationTitle("绘本中心")
    }
}

struct LibraryDetailView: View {
    @ObservedObject var store: LibraryStore
    let book: LibraryBook
    var scope: String? = nil
    var initiallyShelved = false
    var canNarrate = true
    @ObservedObject private var client = FamilyVoiceClient.shared

    var body: some View {
        List {
            Section {
                StoryPageArtwork(profileID: scope == nil ? store.family?.profileID : nil, bookID: book.id,
                                 versionID: book.versionID, page: 0, fallbackStyle: book.art, isCover: true)
                Text(book.title).font(.system(.title, design: .serif, weight: .bold))
                Text("\(book.languageLabel) · \(book.ageLabel) · \(book.pages.count) 页")
                Label(book.source, systemImage: "checkmark.seal")
                if ProductScope.current.localPreview {
                    Text("体验模式使用本机系统音色。").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text(scope == nil ? "文字可在本机阅读。播放家庭旁白时需要联网验证声音授权。" : "打开绘本、翻页和播放旁白时需要联网核对当前许可。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                NavigationLink { LibraryReaderView(store: store, book: book, scope: scope, canNarrate: canNarrate) } label: {
                    Label("打开绘本", systemImage: "book.fill")
                }
                .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                if let scope {
                    if client.isParentSession {
                        ParentAccessLink("管理家庭云书架", systemImage: "bookmark") {
                            OnlineShelfAction(book: book, scope: scope, shelved: initiallyShelved)
                        }
                    }
                } else {
                    Button { store.toggleShelf(book) } label: {
                        Label(book.shelvedAt == nil ? "加入家庭书架" : "移出家庭书架", systemImage: book.shelvedAt == nil ? "bookmark" : "bookmark.fill")
                    }
                    .buttonStyle(SproutButtonStyle(color: .sunshine, wide: true))
                }
                if !ProductScope.current.learningEnabled {
                    ParentAccessLink("举报绘本", systemImage: "flag") {
                        ReadAlongReportView(book: book.id, version: book.versionID)
                    }
                }
                if ProductScope.current.learningEnabled {
                    ParentAccessLink("安排今天共读", systemImage: "calendar") { PlanBookView(store: store, book: book, scope: scope) }
                }
                if canNarrate && (scope == nil || client.isParentSession) {
                    let label = ReadAlongBook.title(book.versionID) == nil ? "家长生成有声版" : "用我的声音生成"
                    ParentAccessLink(ProductScope.current.localPreview ? "选择家人示例音色" : label, systemImage: "waveform") {
                        BookAudioSetup(book: VoiceBook(id: book.id, versionID: book.versionID, title: book.title,
                            locale: book.language, ageMonths: book.minAgeMonths, pages: book.pages,
                            isTemplate: scope != nil || book.featured, preferredVoiceID: book.preferredVoiceID))
                    }
                }
            }
        }
        .navigationTitle("绘本详情")
    }
}

private struct PlanBookView: View {
    @ObservedObject var store: LibraryStore
    let book: LibraryBook
    let scope: String?
    private var planned: Bool { store.tasks.contains { $0.remoteScope == scope && $0.versionID == book.versionID && Calendar.current.isDateInToday($0.day) } }
    var body: some View {
        Form {
            Text(book.title)
            Button(planned ? "已加入今日计划" : "加入今日计划") { store.plan(book, scope: scope) }.disabled(planned)
        }.navigationTitle("安排共读")
    }
}

struct DailyPlanView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var client = FamilyVoiceClient.shared
    private var today: [LibraryPlanItem] {
        let allowed = Set(store.books.filter { $0.cloudOwner == nil || $0.cloudOwner == client.narrationCacheScope }.map(\.versionID))
        return store.tasks.filter { (allowed.contains($0.versionID) || $0.remoteScope != nil) && Calendar.current.isDateInToday($0.day) && ($0.remoteScope == nil || $0.remoteScope == client.libraryScope) }
    }
    var body: some View {
        List {
            if today.isEmpty {
                ContentUnavailableView("今天还没有共读计划", systemImage: "calendar", description: Text("家长可在绘本详情页安排共读。"))
            }
            ForEach(today, id: \.id) { item in
                if let scope = item.remoteScope, let bookID = item.remoteBookID {
                    NavigationLink {
                        OnlineBookDestination(store: store, bookID: bookID, versionID: item.versionID, scope: scope, reader: true)
                    } label: {
                        Label("在线绘本共读", systemImage: item.finishedAt == nil ? "book" : "checkmark.circle.fill")
                    }
                } else if let book = store.books.first(where: { $0.versionID == item.versionID }) {
                    NavigationLink { LibraryReaderView(store: store, book: book) } label: {
                        Label(book.title, systemImage: item.finishedAt == nil ? "book" : "checkmark.circle.fill")
                    }
                }
            }
        }.navigationTitle("今日计划")
    }
}

struct GrowthView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var client = FamilyVoiceClient.shared
    private var visits: [ReadingVisit] {
        let allowed = Set(store.books.filter { $0.cloudOwner == nil || $0.cloudOwner == client.narrationCacheScope }.map(\.versionID))
        return store.visits.filter { visit in
            if let scope = visit.remoteScope { return scope == client.libraryScope }
            return allowed.contains(visit.versionID)
        }
    }
    var body: some View {
        List {
            Section("共读总览") {
                LabeledContent("已完成共读", value: "\(visits.filter { $0.finishedAt != nil }.count) 次")
                LabeledContent("累计活跃时间", value: duration(visits.reduce(0) { $0 + $1.activeSeconds }))
            }
            Section("阅读记录") {
                if visits.isEmpty { Text("打开第一本绘本后，这里会记录共读进度。") }
                ForEach(visits, id: \.id) { visit in
                    if let scope = visit.remoteScope, let bookID = visit.remoteBookID {
                        NavigationLink {
                            OnlineBookDestination(store: store, bookID: bookID, versionID: visit.versionID, scope: scope, reader: true)
                        } label: {
                            VStack(alignment: .leading) {
                                Text("在线绘本共读")
                                Text("\(visit.updatedAt.formatted(date: .abbreviated, time: .shortened)) · 第 \(visit.page + 1) 页 · \(duration(visit.activeSeconds))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else if let book = store.books.first(where: { $0.versionID == visit.versionID }) {
                        NavigationLink {
                            List {
                                Text(book.title).font(.title2)
                                LabeledContent("开始", value: visit.startedAt.formatted())
                                LabeledContent("停留页面", value: "\(visit.page + 1) / \(book.pages.count)")
                                LabeledContent("活跃时长", value: duration(visit.activeSeconds))
                                LabeledContent("状态", value: visit.finishedAt == nil ? "阅读中" : "已完成")
                                NavigationLink(visit.finishedAt == nil ? "继续阅读" : "再读一次") { LibraryReaderView(store: store, book: book) }
                            }.navigationTitle("共读详情")
                        } label: {
                            VStack(alignment: .leading) {
                                Text(book.title)
                                Text("\(visit.updatedAt.formatted(date: .abbreviated, time: .shortened)) · 第 \(visit.page + 1) 页")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }.navigationTitle("共读记录")
    }

    private func duration(_ seconds: Double) -> String {
        let total = Int(seconds)
        return total < 60 ? "\(total) 秒" : "\(total / 60) 分 \(total % 60) 秒"
    }
}

struct ProfileView: View {
    @ObservedObject var store: LibraryStore
    @State private var name = ""
    @State private var months = ""
    @State private var saved = false
    private var valid: Bool {
        months.isEmpty || Int(months).map { (0...240).contains($0) } == true
    }
    var body: some View {
        Form {
            Section("本机宝宝档案") {
                TextField("昵称（选填）", text: $name)
                TextField("当前月龄（选填）", text: $months).keyboardType(.numberPad)
                if let band = store.learningAgeBand {
                    LabeledContent("学习年龄段", value: band.title)
                }
                Text("月龄按整月自动更新，也可以在创作时仅为本篇选择年龄。").font(.footnote)
                if !valid { Text("请输入 0 至 240 之间的整月数。").foregroundStyle(.red) }
            }
            Button("保存档案") {
                store.saveProfile(name: name, age: Int(months))
                saved = store.message == nil
            }
            .disabled(!valid || store.family == nil)
            if saved { Label("已保存在本机", systemImage: "checkmark.circle") }
            if let message = store.message { Text(message).foregroundStyle(.red) }
        }
        .navigationTitle("宝宝档案")
        .onAppear { name = store.family?.nickname ?? ""; months = store.ageMonths.map { String($0) } ?? "" }
        .onChange(of: name) { saved = false }
        .onChange(of: months) { saved = false }
    }
}
