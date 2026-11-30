import SwiftUI

extension OnlineBook {
    @MainActor
    static func fetch(id: UUID, versionID: UUID, scope: String) async throws -> OnlineBook {
        let client = FamilyVoiceClient.shared
        guard client.connected, client.libraryScope == scope else { throw VoiceFailure("请家长重新连接此家庭。") }
        let path = "/books/" + id.uuidString.lowercased() + "/versions/" + versionID.uuidString.lowercased()
        let book = try await client.decode(Self.self, path)
        guard book.readable, book.bookId == id, book.versionId == versionID, client.libraryScope == scope else {
            throw VoiceFailure("该绘本版本已不可用于家庭阅读。")
        }
        return book
    }

    func transientModel() throws -> LibraryBook {
        let months: (Int, Int)
        switch ageBand {
        case "0-23": months = (0, 23)
        case "24-47": months = (24, 47)
        case "48-71": months = (48, 71)
        case "72+": months = (72, .max)
        default: throw LibraryError.invalidBook
        }
        guard readable, ["en", "zh-Hans"].contains(language) else { throw LibraryError.invalidBook }
        let known = LibraryTemplate.originals.contains { $0.id == bookId && $0.versionID == versionId }
        return LibraryBook(id: bookId, versionID: versionId, title: title,
                           language: language == "en" ? "en-US" : "zh-CN", minAgeMonths: months.0, maxAgeMonths: months.1,
                           pages: pages.map(\.text), category: origin == "private" ? "家庭创作" : "授权绘本",
                           art: known ? "garden" : "storybook", source: license?.holder ?? "本家庭已确认",
                           featured: false)
    }
}

private struct CatalogSlice: Decodable {
    let items: [OnlineBook]
    let nextCursor: UUID?
}

private struct CatalogCategories: Decodable {
    struct Category: Decodable, Identifiable { let id: UUID; let name: String }
    let items: [Category]
}

struct OnlineLibraryView: View {
    @ObservedObject var store: LibraryStore
    let scope: String
    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @State private var showShelf = false
    @State private var category: UUID?
    @State private var categories: [CatalogCategories.Category] = []
    @State private var books: [OnlineBook] = []
    @State private var cursor: UUID?
    @State private var loading = false
    @State private var problem: String?
    @State private var request = UUID()

    var body: some View {
        List {
            if scope == client.libraryScope, phase == .active {
                Section {
                    Picker("在线书库", selection: $showShelf) {
                        Text("授权目录").tag(false)
                        Text("家庭云书架").tag(true)
                    }.pickerStyle(.segmented)
                    Picker("分类", selection: $category) {
                        Text("全部").tag(UUID?.none)
                        ForEach(categories) { category in Text(category.name).tag(Optional(category.id)) }
                    }
                }
                ForEach(books) { book in
                    NavigationLink {
                        OnlineBookDestination(store: store, bookID: book.bookId, versionID: book.versionId,
                                              scope: scope, shelved: showShelf, reader: false)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(book.title)
                            Text("\(book.language == "en" ? "English" : "中文") · \(book.pages.count) 页")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let problem {
                    Text(problem).foregroundStyle(.secondary)
                    Button("重新加载") { request = UUID() }
                } else if loading { ProgressView() }
                else if cursor != nil {
                    Button("查看更多") { Task { await load(next: true) } }
                } else if books.isEmpty {
                    Text("暂时没有可阅读的绘本。").foregroundStyle(.secondary)
                }
            } else {
                Text("请家长连接此家庭后查看。")
            }
        }
        .navigationTitle("在线书库")
        .refreshable { await load(next: false) }
        .task(id: "\(showShelf)|\(category?.uuidString ?? "")|\(client.generation)|\(request)|\(phase == .active)") {
            await load(next: false)
        }
    }

    @State private var loadingID = UUID()

    @MainActor
    private func load(next: Bool) async {
        if next && (loading || cursor == nil) { return }
        let id = UUID()
        loadingID = id
        if !next { books = []; cursor = nil }
        guard scope == client.libraryScope, phase == .active else { loading = false; return }
        loading = true
        problem = nil
        defer { if loadingID == id { loading = false } }
        do {
            let path = showShelf ? "/shelf" : "/catalog"
            var query: [URLQueryItem] = []
            if let category { query.append(URLQueryItem(name: "categoryId", value: category.uuidString.lowercased())) }
            if next, let cursor { query.append(URLQueryItem(name: "cursor", value: cursor.uuidString.lowercased())) }
            if !next {
                let list = try await client.decode(CatalogCategories.self, "/categories")
                guard loadingID == id else { return }
                categories = list.items
            }
            let result = try await client.decode(CatalogSlice.self, path, query: query)
            guard loadingID == id, client.libraryScope == scope, !Task.isCancelled else { return }
            let previous = Set(books.map(\.id))
            books.append(contentsOf: result.items.filter { $0.readable && !previous.contains($0.id) })
            cursor = result.nextCursor
        } catch {
            if loadingID == id && !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}

struct OnlineBookDestination: View {
    @ObservedObject var store: LibraryStore
    let bookID: UUID
    let versionID: UUID
    let scope: String
    var shelved = false
    var reader = false

    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @State private var book: LibraryBook?
    @State private var canNarrate = false
    @State private var problem: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if scope != client.libraryScope || phase != .active {
                Text("请家长连接此家庭后查看。")
            } else if let book {
                if reader {
                    LibraryReaderView(store: store, book: book, scope: scope, canNarrate: canNarrate)
                } else {
                    LibraryDetailView(store: store, book: book, scope: scope, initiallyShelved: shelved, canNarrate: canNarrate)
                }
            } else if let problem {
                ContentUnavailableView {
                    Label("当前版本不可用", systemImage: "book.closed")
                } description: {
                    Text(problem)
                } actions: {
                    Button("重试") { retry += 1 }
                }
            } else {
                ProgressView("检查阅读许可")
            }
        }
        .task(id: "\(client.generation)|\(scope)|\(retry)|\(phase == .active)") {
            book = nil
            problem = nil
            guard scope == client.libraryScope, phase == .active else { return }
            do {
                repeat {
                    let checked = try await OnlineBook.fetch(id: bookID, versionID: versionID, scope: scope)
                    try Task.checkCancellation()
                    if book == nil { book = try checked.transientModel() }
                    canNarrate = checked.license?.canNarrate ?? (checked.origin == "private")
                    try await Task.sleep(for: .seconds(15))
                } while !Task.isCancelled
            } catch {
                if !Task.isCancelled { book = nil; problem = error.localizedDescription }
            }
        }
    }
}

struct OnlineShelfAction: View {
    let book: LibraryBook
    let scope: String
    @State var shelved: Bool
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Form {
            Text(book.title)
            Button(shelved ? "移出家庭云书架" : "加入家庭云书架") {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        guard client.libraryScope == scope else { throw VoiceFailure("请重新验证此家庭。") }
                        _ = try await client.object("/shelf/" + book.id.uuidString.lowercased(),
                                                    shelved ? "DELETE" : "PUT",
                                                    shelved ? nil : ["versionId": book.versionID.uuidString.lowercased()])
                        shelved.toggle()
                        message = shelved ? "已加入家庭云书架" : "已移出家庭云书架"
                    } catch { message = error.localizedDescription }
                }
            }.disabled(busy || scope != client.libraryScope)
            if let message { Text(message).foregroundStyle(.secondary) }
        }.navigationTitle("管理家庭云书架")
    }
}
