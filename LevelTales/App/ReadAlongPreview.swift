#if DEBUG
import Foundation

/// Only bundled, reviewed sentences and illustrations can reach the preview shelf.
struct PreviewStory {
    static let classics = ReadAlongBook.shelf

    struct Page {
        let outline: String
        let text: String
        let art: String
    }

    let source: ReadAlongBook
    let pages: [Page]

    init?(source: ReadAlongBook, count: Int) {
        let lines = source.pages.flatMap { page in page.sentences.map { ($0, page.art) } }
        guard [6, 8, 12].contains(count), count <= lines.count else { return nil }
        self.source = source
        let separator = source.language == "zh-CN" ? "" : " "
        pages = (0..<count).map { index in
            let start = index * lines.count / count
            let end = (index + 1) * lines.count / count
            let text = lines[start..<end].map { $0.0 }.joined(separator: separator)
            return Page(outline: lines[start].0, text: text, art: lines[start].1)
        }
    }
}

/// Demo roles point only to system speech. They are never voice IDs or cloud credentials.
struct PreviewCast: Codable {
    private(set) var roles: [String] = []
    private(set) var selections: [UUID: String] = [:]

    mutating func enable(_ role: String) {
        if !roles.contains(role) { roles.append(role) }
    }

    mutating func select(_ role: String?, for version: UUID) {
        selections[version] = role.flatMap { roles.contains($0) ? $0 : nil }
    }

    mutating func remove(_ role: String) {
        roles.removeAll { $0 == role }
        selections = selections.filter { $0.value != role }
    }
}

#if canImport(SwiftUI)
import Combine
import SwiftUI
import UIKit
import AVFoundation

@MainActor
final class PreviewVoicesStore: ObservableObject {
    static let shared = PreviewVoicesStore()
    private static let key = "preview.speech.roles"
    @Published private(set) var cast: PreviewCast {
        didSet {
            if let data = try? JSONEncoder().encode(cast) { UserDefaults.standard.set(data, forKey: Self.key) }
        }
    }

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.key) ?? Data()
        cast = (try? JSONDecoder().decode(PreviewCast.self, from: data)) ?? PreviewCast()
    }

    func enable(_ role: VoiceRelation) { cast.enable(role.rawValue) }
    func remove(_ role: VoiceRelation) { cast.remove(role.rawValue) }
    func select(_ role: String?, for version: UUID) { cast.select(role, for: version) }

    func role(for version: UUID) -> VoiceRelation? {
        guard let name = cast.selections[version], cast.roles.contains(name) else { return nil }
        return VoiceRelation(rawValue: name)
    }

    func speechID(for role: VoiceRelation, locale: String) -> String? {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter {
            !$0.voiceTraits.contains(.isPersonalVoice) && $0.language.caseInsensitiveCompare(locale) == .orderedSame
        }.sorted { $0.quality.rawValue > $1.quality.rawValue }
        let male = role == .father || role == .grandfather
        return voices.first { $0.gender == (male ? .male : .female) }?.identifier ?? voices.first?.identifier
    }
}

struct PreviewVoices: View {
    var book: VoiceBook? = nil
    @ObservedObject private var voices = PreviewVoicesStore.shared
    @State private var relation = VoiceRelation.mother
    @State private var narrator = DevicePageNarrator()
    @State private var sample: Task<Void, Never>?
    @State private var message: String?
    @Environment(\.scenePhase) private var phase

    private var enabled: Bool { voices.cast.roles.contains(relation.rawValue) }

    @Environment(\.sproutTheme) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    SproutMascot(pose: .holdBook, size: 72)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book?.title ?? "今天听谁讲？").font(SproutTheme.heading)
                        Text("本机示例 · 不录音、不上传、不克隆").font(SproutTheme.meta)
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.selectionSurface, in: RoundedRectangle(cornerRadius: 24))
                Text("选一位家人").font(SproutTheme.bookTitle)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 10)], spacing: 10) {
                    ForEach(VoiceRelation.allCases) { role in
                        roleCard(role)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(relation.label + " · 示例音色").font(SproutTheme.bookTitle)
                        Spacer()
                        Button(sample == nil ? "试听" : "停止", systemImage: sample == nil ? "play.fill" : "stop.fill") {
                            if sample == nil { listen() } else { stop() }
                        }.buttonStyle(ReadAlongJelly(tone: .honey, compact: true))
                    }
                    Text("使用设备已安装的声音，部分角色可能听起来相似。")
                        .font(SproutTheme.meta).foregroundStyle(palette.secondary)
                    if !enabled || book != nil {
                        Button {
                            stop()
                            voices.enable(relation)
                            if let book { voices.select(relation.rawValue, for: book.versionID) }
                            message = book == nil ? "已启用，去绘本详情选择这位家人。" : "已选好，返回绘本后使用临时设备朗读。"
                        } label: {
                            Text(book == nil ? "启用" + relation.label + "的声音" : "让" + relation.label + "讲这本书")
                                .frame(maxWidth: .infinity)
                        }.buttonStyle(ReadAlongJelly())
                    }
                    if enabled {
                        Button("移除" + relation.label + "示例音色", role: .destructive) {
                            stop()
                            voices.remove(relation)
                            message = nil
                        }.frame(minHeight: 44)
                    }
                    if let message { Text(message).font(.footnote) }
                }.padding(16).modifier(SproutCard())
                if let book, let role = voices.role(for: book.versionID) {
                    Button("当前为" + role.label + " · 恢复默认旁白") {
                        stop()
                        voices.select(nil, for: book.versionID)
                        message = nil
                    }.frame(minHeight: 44)
                }
            }.padding(18).frame(maxWidth: 580).frame(maxWidth: .infinity)
        }
        .foregroundStyle(palette.ink)
        .background(palette.background.ignoresSafeArea())
        .navigationTitle("家庭声音")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: relation) { stop(); message = nil }
        .onChange(of: phase) { if phase != .active { stop() } }
        .onDisappear { stop() }
    }

    private func roleCard(_ role: VoiceRelation) -> some View {
        let faces: [VoiceRelation: String] = [.mother: "👩", .father: "👨", .grandmother: "👵", .grandfather: "👴", .other: "😊"]
        let active = voices.cast.roles.contains(role.rawValue)
        return Button { relation = role } label: {
            VStack(spacing: 5) {
                Text(faces[role] ?? "😊").font(.largeTitle)
                Text(role.label).font(.headline)
                Text(active ? "已启用" : "可试听").font(.caption)
            }.frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(relation == role ? palette.selectionSurface : palette.secondarySurface, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(palette.accent, lineWidth: relation == role ? 2 : 0))
        }.buttonStyle(.plain).accessibilityAddTraits(relation == role ? .isSelected : [])
    }

    private func listen() {
        message = nil
        let locale = book?.locale ?? "zh-CN"
        let text = book?.pages.first ?? "小兔打开窗户，月亮正在对它微笑。"
        let voice = voices.speechID(for: relation, locale: locale)
        sample = Task {
            defer { if !Task.isCancelled { sample = nil } }
            do { try await narrator.speak(text, language: locale, voiceID: voice) }
            catch is CancellationError {} catch { message = error.localizedDescription }
        }
    }

    private func stop() {
        sample?.cancel()
        sample = nil
        narrator.stop()
    }
}

struct PreviewStoryStudio: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var voices = PreviewVoicesStore.shared
    @State private var language = ReadAlongLanguage.chinese
    @State private var count = 6
    @State private var story: PreviewStory?
    @State private var reviewing = false
    @State private var shortPages = Set<Int>()
    @State private var narrator = ""
    @State private var message: String?
    @State private var published: UUID?

    @Environment(\.dynamicTypeSize) private var typeSize
    private let palette = SproutTheme.day

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let published, let book = store.readAlongBooks.first(where: { $0.versionID == published }) {
                    finished(book)
                } else if let story {
                    review(story)
                } else {
                    parameters
                }
                if let message { SproutMessage(text: message) }
            }
            .padding(18)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .id(stepTitle)
        .background(palette.background.ignoresSafeArea())
        .foregroundStyle(palette.ink)
        .navigationTitle(stepTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var stepTitle: String {
        if published != nil { return "我的作品" }
        if story == nil { return "AI 生成绘本" }
        return reviewing ? "成品审核" : "审核大纲"
    }

    private var parameters: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                SproutMascot(pose: .holdBook, size: typeSize.isAccessibilitySize ? 50 : 76)
                VStack(alignment: .leading, spacing: 5) {
                    Text("今天讲哪个故事？").font(SproutTheme.heading)
                    Text("点封面看大纲，再做成自己的绘本。").font(SproutTheme.meta)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(palette.lavender, in: RoundedRectangle(cornerRadius: 24))

            VStack(alignment: .leading, spacing: 10) {
                optionRow("语言") {
                    option("中文", selected: language == .chinese) { language = .chinese }
                    option("English", selected: language == .english) { language = .english }
                }
                optionRow("页数") {
                    ForEach([6, 8, 12], id: \.self) { number in
                        option("\(number) 页", selected: count == number) { count = number }
                    }
                }
            }.padding(12).modifier(SproutCard())

            Label("本机体验 · 使用现有故事，不调用 AI 或扣额度", systemImage: "leaf.fill")
                .font(SproutTheme.meta).foregroundStyle(palette.secondary)
            shelf("经典故事", icon: "star.fill", books: PreviewStory.classics)
        }
    }

    private func optionRow<Choices: View>(_ title: String, @ViewBuilder choices: () -> Choices) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                                  : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(title).font(SproutTheme.meta).foregroundStyle(palette.secondary).fixedSize()
            choices()
        }
    }

    private func option(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(.subheadline, design: .rounded, weight: .bold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? Color.white : palette.ink)
                .background(selected ? palette.accent : palette.secondarySurface, in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func shelf(_ title: String, icon: String, books: [ReadAlongBook]) -> some View {
        let titles = books.filter { $0.language == language.rawValue && $0.pages.count >= count }
        if !titles.isEmpty {
            Label(title, systemImage: icon).font(SproutTheme.bookTitle)
                .accessibilityAddTraits(.isHeader)
            let columns = [GridItem(.adaptive(minimum: typeSize >= .xxLarge ? 260 : 134), spacing: 14, alignment: .top)]
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(titles, id: \.versionID) { book in
                    Button {
                        story = PreviewStory(source: book, count: count)
                        message = story == nil ? "这个故事暂时无法分页，请换一本。" : nil
                    } label: {
                        VStack(alignment: .leading, spacing: 9) {
                            if let first = book.pages.first { illustration(book.cover ?? first.art, isCover: book.cover != nil) }
                            HStack(spacing: 5) {
                                Text(book.title).font(SproutTheme.bookTitle)
                                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(palette.accent)
                            }.padding(.horizontal, 4).padding(.bottom, 5)
                        }.padding(8).modifier(SproutCard(radius: 20)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(book.title)
                    .accessibilityHint("查看 \(count) 页大纲")
                }
            }
        }
    }

    private func illustration(_ asset: String, isCover: Bool = false) -> some View {
        Color.clear.aspectRatio(isCover ? 4.0 / 3.0 : 1.6, contentMode: .fit)
            .overlay {
                if let url = ReadAlongBook.media(asset), let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else { SproutMascot(pose: .holdBook, size: 52) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14)).accessibilityHidden(true)
    }

    private func review(_ draft: PreviewStory) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(draft.source.title).font(SproutTheme.heading)
                Spacer()
                Button(reviewing ? "返回大纲" : "换个故事") {
                    if reviewing { reviewing = false } else { reset() }
                }.frame(minHeight: 44).foregroundStyle(palette.accent)
            }
            Text(reviewing ? "确认后会加入本机体验书架。" : "每页先看第一句，下一步查看插画和全文。")
                .font(SproutTheme.meta).foregroundStyle(palette.secondary)
            ForEach(draft.pages.indices, id: \.self) { index in
                pageCard(draft.pages[index], index: index)
            }
            if reviewing {
                Picker("旁白", selection: $narrator) {
                    Text("故事女声 · 试听版").tag("")
                    ForEach(voices.cast.roles, id: \.self) { key in
                        if let role = VoiceRelation(rawValue: key) { Text(role.label + " · 本机示例").tag(key) }
                    }
                }.pickerStyle(.menu).frame(minHeight: 44)
            }
            Button {
                if reviewing { publish(draft) } else { reviewing = true }
            } label: {
                Text(reviewing ? "确认加入我的作品" : "查看插画和全文").frame(maxWidth: .infinity)
            }.buttonStyle(ReadAlongJelly(tone: .honey))
        }
    }

    private func pageCard(_ page: PreviewStory.Page, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("第 \(index + 1) 页").font(SproutTheme.meta).foregroundStyle(palette.accent)
            if reviewing { illustration(page.art) }
            Text(reviewing && !shortPages.contains(index) ? page.text : page.outline)
            if reviewing && page.text != page.outline {
                Button(shortPages.contains(index) ? "恢复完整文字" : "这一页只读第一句") {
                    if !shortPages.insert(index).inserted { shortPages.remove(index) }
                }.frame(minHeight: 44).foregroundStyle(palette.accent)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).modifier(SproutCard())
    }

    private func finished(_ book: LibraryBook) -> some View {
        VStack(spacing: 18) {
            SproutMascot(pose: .cheer, size: 96)
            Text("已加入我的作品").font(SproutTheme.heading)
            ReadAlongCover(book: book, profile: store.family?.profileID)
                .clipShape(RoundedRectangle(cornerRadius: 22))
            Text(book.title).font(SproutTheme.bookTitle)
            NavigationLink {
                ReadAlongBookDetails(store: store, book: book)
            } label: {
                Label("打开绘本", systemImage: "book.fill").frame(maxWidth: .infinity)
            }.buttonStyle(ReadAlongJelly(tone: .honey))
            Button("再编一本") { reset() }.frame(minHeight: 44)
        }
    }

    private func reset() {
        published = nil
        story = nil
        shortPages = []
        reviewing = false
        message = nil
        narrator = ""
    }

    private func publish(_ draft: PreviewStory) {
        guard let profile = store.family?.profileID, published == nil else { return }
        let scope = StoryIllustrationStore.Scope(profile: profile, book: UUID(), version: UUID())
        let source = draft.source
        do {
            for (index, page) in draft.pages.enumerated() {
                guard let url = ReadAlongBook.media(page.art) else { throw LibraryError.invalidBook }
                try StoryIllustrationStore.saveReadAlong(Data(contentsOf: url), page: index + 1, in: scope)
            }
            let text = draft.pages.enumerated().map { shortPages.contains($0.offset) ? $0.element.outline : $0.element.text }
            try store.publishApproved(bookID: scope.book, versionID: scope.version, title: source.title + " · 体验版",
                                      language: source.language, minAgeMonths: source.ageBand == "0–3" ? 0 : 36,
                                      maxAgeMonths: source.ageBand == "0–3" ? 35 : 71, pages: text,
                                      topic: ReadAlongTopic(category: source.category))
            voices.select(narrator, for: scope.version)
            message = nil
            published = scope.version
        } catch {
            try? StoryIllustrationStore.removeReadAlong(in: scope)
            message = "没有保存成功，请重试。"
        }
    }
}

struct PreviewAccessView: View {
    @AppStorage("preview.mockPurchase") private var unlocked = false
    @State private var status = "可在这里模拟购买或恢复。体验书架始终开放。"

    var body: some View {
        Form {
            Section("免登录体验 · 不会扣款") {
                LabeledContent("示例权益", value: unlocked ? "已解锁" : "未解锁")
                Text(status).font(.footnote)
                if unlocked {
                    Button("模拟退款") { unlocked = false; status = "已模拟收回权益。" }
                } else {
                    Button("模拟购买") { unlocked = true; status = "已模拟购买成功。" }
                }
                Button("模拟恢复购买") { status = unlocked ? "已恢复示例权益。" : "已模拟退款，没有可恢复的权益。" }
            }
        }.navigationTitle("购买与恢复")
    }
}
#endif
#endif
