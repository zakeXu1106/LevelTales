import ImagePlayground
import SwiftUI
import UIKit

@MainActor
enum StoryIllustrationStore {
    struct Scope: Equatable, Hashable {
        let profile: UUID
        let book: UUID
        let version: UUID
    }

    struct Published: Codable, Equatable {
        let character: StoryCharacter
        let scenes: [StoryIllustrationScene]
        let backgrounds: [StoryIllustrationCandidate]
    }

    private static let maximumBytes = 2_000_000

    static func publish(_ draft: StoryDraft, profile: UUID, then saveBook: () throws -> Void) throws {
        guard draft.isApproved, let text = draft.text else { throw StoryIssue.reviewRequired }
        let scope = Scope(profile: profile, book: draft.bookID, version: draft.versionID)
        let items = (draft.illustrations ?? []).sorted { $0.page < $1.page }
        guard Set(items.map(\.page)).count == items.count, items.allSatisfy({ item in
            item.reviewed && text.pages.indices.contains(item.page) && image(item, in: scope) != nil
        }) else { throw ArtIssue.missingImage }

        let byPage = Dictionary(items.map { ($0.page, $0.scene) }, uniquingKeysWith: { first, _ in first })
        let metadata = Published(character: draft.brief.character, scenes: text.pages.enumerated().map { offset, page in
            byPage[offset] ?? .suggestion(for: page)
        }, backgrounds: items)
        let folder = directory(scope)
        let file = folder.appending(path: "published.json")
        let existed = FileManager.default.fileExists(atPath: file.path)
        if existed {
            guard approved(in: scope) == metadata else { throw ArtIssue.immutable }
        } else {
            try prepare(folder)
            try JSONEncoder().encode(metadata).write(to: file, options: [.atomic, .completeFileProtection])
        }
        do {
            try saveBook()
        } catch {
            if !existed { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }

    static func approved(in scope: Scope) -> Published? {
        let file = directory(scope).appending(path: "published.json")
        guard let data = try? Data(contentsOf: file), data.count <= 16_384 else { return nil }
        return try? JSONDecoder().decode(Published.self, from: data)
    }

    static func save(_ image: UIImage, candidate: StoryIllustrationCandidate, in scope: Scope) throws {
        let folder = directory(scope)
        guard !FileManager.default.fileExists(atPath: folder.appending(path: "published.json").path) else {
            throw ArtIssue.immutable
        }
        let size = image.size
        let largest = max(size.width, size.height)
        guard largest.isFinite, largest > 0 else { throw ArtIssue.missingImage }
        let factor = min(1, 720 / largest)
        let outputSize = CGSize(width: max(1, size.width * factor), height: max(1, size.height * factor))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: outputSize, format: format)
        let data = renderer.jpegData(withCompressionQuality: 0.81) { _ in
            image.draw(in: CGRect(origin: .zero, size: outputSize))
        }
        guard data.count <= maximumBytes else { throw ArtIssue.missingImage }
        try prepare(folder)
        try data.write(to: imageURL(candidate.id, in: scope), options: [.atomic, .completeFileProtection])
    }

    static func image(_ candidate: StoryIllustrationCandidate, in scope: Scope) -> UIImage? {
        guard let data = try? Data(contentsOf: imageURL(candidate.id, in: scope)), data.count <= maximumBytes else {
            return nil
        }
        return UIImage(data: data)
    }

    static func removeUnpublishedImage(_ candidate: StoryIllustrationCandidate, in scope: Scope) {
        let folder = directory(scope)
        guard !FileManager.default.fileExists(atPath: folder.appending(path: "published.json").path) else { return }
        try? FileManager.default.removeItem(at: imageURL(candidate.id, in: scope))
    }

    static func removeUnpublishedRevision(in scope: Scope) {
        let folder = directory(scope)
        guard !FileManager.default.fileExists(atPath: folder.appending(path: "published.json").path) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    static func removeReadAlong(in scope: Scope) throws {
        let location = directory(scope)
        if FileManager.default.fileExists(atPath: location.path) { try FileManager.default.removeItem(at: location) }
    }

    static func hasReadAlong(page: Int, digest: String, in scope: Scope) -> Bool {
        let location = directory(scope).appending(path: "read-along-\(page).image")
        return VerifiedAudioFile.matches(location, digest: digest) && readAlongImage(page: page, in: scope) != nil
    }

    static func saveReadAlong(_ data: Data, page: Int, in scope: Scope) throws {
        guard (1...16).contains(page), data.count <= 2 * 1024 * 1024 else { throw ArtIssue.missingImage }
        let location = directory(scope)
        try prepare(location)
        try data.write(to: location.appending(path: "read-along-\(page).image"), options: [.atomic, .completeFileProtection])
    }

    static func readAlongImage(page: Int, in scope: Scope) -> UIImage? {
        let location = directory(scope).appending(path: "read-along-\(page).image")
        guard let data = try? Data(contentsOf: location), data.count <= 2 * 1024 * 1024 else { return nil }
        return UIImage(data: data)
    }

    static func removeAll(for profile: UUID) throws {
        let folder = root.appending(path: profile.uuidString, directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    private static var root: URL {
        URL.applicationSupportDirectory.appending(path: "LevelTales/FamilyStoryArt", directoryHint: .isDirectory)
    }

    private static func directory(_ scope: Scope) -> URL {
        root.appending(path: scope.profile.uuidString, directoryHint: .isDirectory)
            .appending(path: scope.book.uuidString, directoryHint: .isDirectory)
            .appending(path: scope.version.uuidString, directoryHint: .isDirectory)
    }

    private static func imageURL(_ id: UUID, in scope: Scope) -> URL {
        directory(scope).appending(path: id.uuidString + ".jpg")
    }

    private static func prepare(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var path = root
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try path.setResourceValues(attributes)
    }
}

private enum ArtIssue: LocalizedError {
    case unavailable
    case missingImage
    case immutable

    var errorDescription: String? {
        switch self {
        case .unavailable: "这台设备暂时无法生成 AI 场景。仍可使用随书角色图。"
        case .missingImage: "未能读取此页图片。请移除图片，或重新生成后再确认。"
        case .immutable: "这版插画已发布。请先编辑正文建立新版本。"
        }
    }
}

@MainActor
private enum StorySceneGenerator {
    static var supportsAutomaticRendering: Bool {
        ImagePlaygroundViewController.isAvailable
    }

    static func make(_ scene: StoryIllustrationScene) async throws -> UIImage {
        // TODO(real-device): Verify Image Playground availability and generation cancellation.
        guard supportsAutomaticRendering else { throw ArtIssue.unavailable }
        let creator = try await ImageCreator()
        guard creator.availableStyles.contains(.illustration) else { throw ArtIssue.unavailable }
        let concepts: [ImagePlaygroundConcept] = [
            .text("A gentle flat children's picture book background showing \(scene.backdrop). Broad clean shapes and a soft pastel palette."),
            .text("Scenery only. Leave the bottom-left area clear. No people, animals, faces, characters, letters or logos.")
        ]
        let images = creator.images(for: concepts, style: .illustration, limit: 1)
        for try await result in images {
            try Task.checkCancellation()
            return UIImage(cgImage: result.cgImage)
        }
        throw ArtIssue.missingImage
    }
}

@MainActor
struct StoryArtworkEditor: View {
    let studio: StoryWorkspace
    let scope: StoryIllustrationStore.Scope

    @Environment(\.scenePhase) private var phase
    @State private var scenes: [Int: StoryIllustrationScene] = [:]
    @State private var work: Task<Void, Never>?
    @State private var deadline: Task<Void, Never>?
    @State private var currentPage: Int?
    @State private var issue: String?

    var body: some View {
        Section {
            if let text = studio.draft.text {
                Label("各页使用同一个\(studio.draft.brief.character.label)形象", systemImage: "paintpalette")
                if !StorySceneGenerator.supportsAutomaticRendering {
                    Text("这台设备暂时无法生成 AI 场景，可使用随书图画。").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(text.pages.indices, id: \.self) { page in
                    let candidate = studio.draft.illustrations?.first { $0.page == page }
                    let selection = scenes[page] ?? candidate?.scene ?? .suggestion(for: text.pages[page])
                    let background = candidate.flatMap { StoryIllustrationStore.image($0, in: scope) }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("第 \(page + 1) 页插画").font(.headline)
                        Text(text.pages[page]).font(.footnote).foregroundStyle(.secondary)
                        StorySceneArt(character: studio.draft.brief.character, scene: candidate?.scene ?? .suggestion(for: text.pages[page]),
                                      background: background)
                        if !studio.draft.isApproved {
                            if StorySceneGenerator.supportsAutomaticRendering {
                                Picker("AI 场景", selection: Binding(get: { selection }, set: { scenes[page] = $0 })) {
                                    ForEach(StoryIllustrationScene.allCases) { scene in
                                        Text(scene.label).tag(scene)
                                    }
                                }.disabled(currentPage != nil)
                                if currentPage == page {
                                    ProgressView("正在生成场景")
                                    Button("停止生成") { cancel() }
                                } else {
                                    Button(candidate == nil ? "生成本页场景" : "重新生成场景") { generate(page, scene: selection) }
                                        .disabled(currentPage != nil)
                                }
                            }
                            if let candidate {
                                if background == nil {
                                    Text("生成图已无法读取。请移除或重新生成。")
                                        .font(.footnote).foregroundStyle(.red)
                                } else if candidate.reviewed {
                                    Label("插画已确认", systemImage: "checkmark.seal")
                                } else {
                                    Button("确认这张插画适合孩子") {
                                        studio.edit { $0.reviewIllustration(page: page, id: candidate.id) }
                                    }.disabled(currentPage != nil)
                                }
                                Button("移除此 AI 场景", role: .destructive) { remove(candidate) }
                                    .disabled(currentPage != nil)
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
            if let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text("逐页插画")
        } footer: {
            Text("AI 只绘制选定的场景。请查看每张生成图，确认没有陌生人物、文字或不适合孩子的内容。未生成的页面使用随书图画。")
        }
        .onDisappear { cancel() }
        .onChange(of: phase) { _, next in if next != .active { cancel() } }
        .onChange(of: studio.draft.isApproved) { _, approved in if approved { cancel() } }
    }

    private func remove(_ candidate: StoryIllustrationCandidate) {
        studio.edit { $0.discardIllustration(page: candidate.page) }
        if studio.draft.illustrations?.contains(where: { $0.id == candidate.id }) != true {
            StoryIllustrationStore.removeUnpublishedImage(candidate, in: scope)
        }
    }

    private func cancel() {
        work?.cancel()
        deadline?.cancel()
        work = nil
        deadline = nil
        currentPage = nil
    }

    private func generate(_ page: Int, scene: StoryIllustrationScene) {
        guard currentPage == nil, phase == .active, studio.draft.versionID == scope.version,
              !studio.draft.isApproved, studio.draft.hasPassedSafety else { return }
        currentPage = page
        issue = nil
        let candidate = StoryIllustrationCandidate(id: UUID(), page: page, scene: scene, reviewed: false)
        let previous = studio.draft.illustrations?.first { $0.page == page }
        let task = Task {
            do {
                let image = try await StorySceneGenerator.make(scene)
                try Task.checkCancellation()
                guard studio.draft.versionID == scope.version, !studio.draft.isApproved else { return }
                try StoryIllustrationStore.save(image, candidate: candidate, in: scope)
                studio.edit { $0.stageIllustration(candidate, for: scope.version) }
                if studio.draft.illustrations?.contains(where: { $0.id == candidate.id }) == true {
                    if let previous { StoryIllustrationStore.removeUnpublishedImage(previous, in: scope) }
                } else {
                    StoryIllustrationStore.removeUnpublishedImage(candidate, in: scope)
                    issue = "图片草稿没有保存，请重试。"
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { issue = "暂时未能生成场景。可重试，或继续使用随书图画。" }
            }
            if !Task.isCancelled { cancel() }
        }
        work = task
        deadline = Task {
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            if !Task.isCancelled {
                issue = "生成超时。可以重试，或继续使用随书图画。"
                cancel()
            }
        }
    }
}

@MainActor
struct StoryPageArtwork: View {
    let profileID: UUID?
    let bookID: UUID
    let versionID: UUID
    let page: Int
    let fallbackStyle: String
    var isCover = false

    private var scope: StoryIllustrationStore.Scope? {
        profileID.map { StoryIllustrationStore.Scope(profile: $0, book: bookID, version: versionID) }
    }

    private struct PageKey: Equatable {
        let scope: StoryIllustrationStore.Scope?
        let page: Int
    }

    private struct Presentation {
        let key: PageKey
        let character: StoryCharacter
        let scene: StoryIllustrationScene
        let background: UIImage?
    }

    @State private var artwork: Presentation?

    var body: some View {
        let key = PageKey(scope: scope, page: page)
        Group {
            if let scope = key.scope, let image = StoryIllustrationStore.readAlongImage(page: page + 1, in: scope) {
                Image(uiImage: image).resizable().scaledToFit().accessibilityHidden(true)
            } else if let entry = ReadAlongBook.title(versionID), entry.pages.indices.contains(page),
               let url = (isCover ? entry.coverURL : ReadAlongBook.media(entry.pages[page].art)), let art = UIImage(contentsOfFile: url.path) {
                Image(uiImage: art).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 16)).accessibilityHidden(true)
            } else if let artwork, artwork.key == key {
                StorySceneArt(character: artwork.character, scene: artwork.scene, background: artwork.background)
            } else {
                LibraryIllustration(style: fallbackStyle, page: page)
            }
        }
        .task(id: key) {
            guard let scope = key.scope, let art = StoryIllustrationStore.approved(in: scope),
                  art.scenes.indices.contains(key.page), !Task.isCancelled else {
                artwork = nil
                return
            }
            let candidate = art.backgrounds.first { $0.page == key.page && $0.reviewed }
            artwork = Presentation(key: key, character: art.character, scene: art.scenes[key.page],
                                   background: candidate.flatMap { StoryIllustrationStore.image($0, in: scope) })
        }
    }
}

private struct StorySceneArt: View {
    let character: StoryCharacter
    let scene: StoryIllustrationScene
    let background: UIImage?

    var body: some View {
        GeometryReader { reader in
            ZStack {
                if let background {
                    Image(uiImage: background)
                        .resizable().scaledToFill()
                        .frame(width: reader.size.width, height: reader.size.height)
                        .clipped()
                } else {
                    landscape(size: reader.size)
                }
                StoryCharacterSticker(character: character)
                    .frame(width: reader.size.width * 0.28, height: reader.size.height * 0.60)
                    .padding(reader.size.width * 0.07)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .aspectRatio(1.7, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(character.label) · \(scene.label)")
    }

    private func landscape(size: CGSize) -> some View {
        let swatches: (Color, Color, Color) = switch scene {
        case .garden: (.init(red: 0.90, green: 0.97, blue: 0.91), .mint, .yellow)
        case .forest: (.init(red: 0.86, green: 0.95, blue: 0.89), .green, .yellow)
        case .coast: (.init(red: 0.84, green: 0.95, blue: 1), .cyan, .yellow)
        case .home: (.init(red: 1, green: 0.94, blue: 0.86), .orange, .yellow)
        case .meadow: (.init(red: 0.93, green: 0.96, blue: 0.84), .green, .yellow)
        case .nightSky: (.init(red: 0.67, green: 0.73, blue: 0.93), .indigo, .white)
        }
        return ZStack(alignment: .bottomTrailing) {
            swatches.0
            Ellipse().fill(swatches.1.opacity(0.32)).frame(width: size.width, height: size.height * 0.60)
                .offset(x: -size.width * 0.3, y: size.height * 0.15)
            Ellipse().fill(swatches.1.opacity(0.40)).frame(width: size.width, height: size.height * 0.55)
                .offset(x: size.width * 0.20, y: size.height * 0.16)
            Circle().fill(swatches.2.opacity(0.74)).frame(width: size.height * 0.22, height: size.height * 0.22)
                .padding(size.height * 0.14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }
}

private struct StoryCharacterSticker: View {
    let character: StoryCharacter

    var body: some View {
        Canvas { context, size in
            let origin = min(size.width, size.height) / 104
            var drawing = context
            drawing.translateBy(x: (size.width - 104 * origin) / 2, y: size.height - 104 * origin)
            drawing.scaleBy(x: origin, y: origin)
            let ink = Color(red: 0.20, green: 0.18, blue: 0.25)
            let tint: Color = switch character {
            case .rabbit: .init(red: 0.82, green: 0.62, blue: 0.88)
            case .bear: .init(red: 0.76, green: 0.48, blue: 0.28)
            case .fox: .init(red: 0.94, green: 0.48, blue: 0.25)
            case .robot: .init(red: 0.33, green: 0.70, blue: 0.72)
            }
            func oval(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ fill: Color,
                      outline: Color? = nil) {
                let path = Path(ellipseIn: CGRect(x: x, y: y, width: width, height: height))
                drawing.fill(path, with: .color(fill))
                if let outline { drawing.stroke(path, with: .color(outline), lineWidth: 1.7) }
            }
            oval(8, 88, 88, 12, ink.opacity(0.18))
            oval(27, 62, 50, 32, tint, outline: ink)
            switch character {
            case .rabbit:
                oval(27, 5, 15, 37, tint, outline: ink)
                oval(62, 5, 15, 37, tint, outline: ink)
                oval(32, 9, 5, 21, .pink.opacity(0.54))
                oval(67, 9, 5, 21, .pink.opacity(0.54))
            case .bear:
                oval(17, 25, 25, 24, tint, outline: ink)
                oval(62, 25, 25, 24, tint, outline: ink)
            case .fox:
                for x: CGFloat in [18, 63] {
                    let ear = Path { path in
                        path.move(to: CGPoint(x: x, y: 48))
                        path.addLine(to: CGPoint(x: x + 4, y: 19))
                        path.addLine(to: CGPoint(x: x + 25, y: 44))
                        path.closeSubpath()
                    }
                    drawing.fill(ear, with: .color(tint))
                    drawing.stroke(ear, with: .color(ink), style: StrokeStyle(lineWidth: 1.7, lineJoin: .round))
                }
            case .robot:
                oval(49, 14, 7, 27, ink)
                oval(45, 13, 15, 12, .yellow, outline: ink)
            }
            oval(16, 33, 72, 45, tint, outline: ink)
            oval(36, 54, 31, 18, .white.opacity(0.72))
            oval(36, 47, 5, 6, ink)
            oval(63, 47, 5, 6, ink)
            oval(49, 57, 7, 5, ink)
            oval(28, 57, 10, 6, .pink.opacity(0.42))
            oval(67, 57, 10, 6, .pink.opacity(0.42))
        }
        .accessibilityHidden(true)
    }
}
