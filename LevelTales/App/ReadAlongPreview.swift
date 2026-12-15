#if DEBUG
import Foundation

/// Only bundled, reviewed sentences and illustrations can reach the preview shelf.
struct PreviewStory {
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
        }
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

    var body: some View {
        Form {
            Section {
                Label("声音体验 · 使用本机系统音色", systemImage: "speaker.wave.2.fill")
                Text("不会录音、上传或克隆。设备可用音色少时，不同角色可能听起来一样。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section(book?.title ?? "选择家人角色") {
                Picker("讲故事的人", selection: $relation) {
                    ForEach(VoiceRelation.allCases) { role in
                        Text(role.label).tag(role)
                    }
                }
                Button(sample == nil ? "试听示例" : "停止试听") {
                    if sample == nil { listen() } else { stop() }
                }
                if !enabled {
                    Button("启用\(relation.label)示例音色") { voices.enable(relation) }
                } else if let book {
                    Button("用\(relation.label)的示例音色读这本书") {
                        voices.select(relation.rawValue, for: book.versionID)
                    }
                } else {
                    Label("已启用，可在绘本详情选择", systemImage: "checkmark.circle.fill")
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            if let book, let role = voices.role(for: book.versionID) {
                Section("本书旁白") {
                    Text("\(role.label) · 示例音色。回到绘本后选择「临时朗读」即可收听。")
                    Button("恢复默认朗读") { voices.select(nil, for: book.versionID) }
                }
            }
            if !voices.cast.roles.isEmpty {
                Section("已启用的角色") {
                    ForEach(voices.cast.roles, id: \.self) { key in
                        if let role = VoiceRelation(rawValue: key) {
                            Button("移除\(role.label)示例音色", role: .destructive) {
                                stop()
                                voices.remove(role)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("家庭声音")
        .onChange(of: relation) { stop(); message = nil }
        .onChange(of: phase) { if phase != .active { stop() } }
        .onDisappear { stop() }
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
    @State private var count = 8
    @State private var story: PreviewStory?
    @State private var reviewing = false
    @State private var shortPages = Set<Int>()
    @State private var narrator = ""
    @State private var message: String?
    @State private var published: UUID?

    var body: some View {
        Form {
            Section {
                Label("免登录创作体验", systemImage: "paintbrush.fill")
                Text("用内置故事演示创作流程，不调用 AI，不消耗名额。确认后仅加入本机体验书架。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let published, let book = store.readAlongBooks.first(where: { $0.versionID == published }) {
                Section("已加入「我的作品」") {
                    NavigationLink(book.title) { ReadAlongBookDetails(store: store, book: book) }
                    Button("再编一本") { reset() }
                }
            } else if let story {
                review(story)
            } else {
                parameters
            }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .navigationTitle(stepTitle)
    }

    private var stepTitle: String {
        if published != nil { return "我的作品" }
        if story == nil { return "给孩子编故事" }
        return reviewing ? "成品审核" : "审核大纲"
    }

    private var parameters: some View {
        Group {
            Picker("语言", selection: $language) {
                ForEach(ReadAlongLanguage.allCases) { Text($0.title).tag($0) }
            }
            Picker("页数", selection: $count) {
                ForEach([6, 8, 12], id: \.self) { Text("\($0) 页").tag($0) }
            }.pickerStyle(.segmented)
            Section("选择一个故事，先看大纲") {
                ForEach(ReadAlongBook.bundled.filter { $0.language == language.rawValue }, id: \.versionID) { book in
                    Button(book.title) {
                        story = PreviewStory(source: book, count: count)
                        message = story == nil ? "这个故事暂时无法分页，请换一本。" : nil
                    }
                }
            }
        }
    }

    @ViewBuilder private func review(_ draft: PreviewStory) -> some View {
        Section(draft.source.title) {
            ForEach(draft.pages.indices, id: \.self) { index in
                let page = draft.pages[index]
                VStack(alignment: .leading, spacing: 8) {
                    Text("第 \(index + 1) 页").font(.caption.bold())
                    if reviewing, let url = ReadAlongBook.media(page.art), let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    Text(reviewing && !shortPages.contains(index) ? page.text : page.outline)
                    if reviewing && page.text != page.outline {
                        Button(shortPages.contains(index) ? "恢复完整文字" : "这一页只读第一句") {
                            if !shortPages.insert(index).inserted { shortPages.remove(index) }
                        }.buttonStyle(.borderless)
                    }
                }
            }
        }
        Section {
            if reviewing {
                Picker("旁白", selection: $narrator) {
                    Text("临时设备朗读").tag("")
                    ForEach(voices.cast.roles, id: \.self) { key in
                        if let role = VoiceRelation(rawValue: key) { Text(role.label + " · 示例音色").tag(key) }
                    }
                }
                Button("家长确认，加入我的作品") { publish(draft) }
                Button("返回大纲") { reviewing = false }
            } else {
                Button("就按这个生成示例绘本") { reviewing = true }
            }
            Button("重新选故事") { reset() }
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
