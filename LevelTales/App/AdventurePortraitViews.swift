import CoreImage
import Foundation
import ImageIO
import ImagePlayground
import OSLog
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

@MainActor
enum AdventurePortraitDisk {
    private static func directory(for profile: UUID) -> URL {
        URL.applicationSupportDirectory
            .appending(path: "LevelTales/AdventurePortraits", directoryHint: .isDirectory)
            .appending(path: profile.uuidString, directoryHint: .isDirectory)
    }

    private static func file(for profile: UUID) -> URL {
        directory(for: profile).appending(path: "portrait.png")
    }

    static func portrait(for profile: UUID) -> UIImage? {
        let url = file(for: profile)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= AdventurePortraitImage.maximumResult,
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    static func save(_ data: Data, for profile: UUID) throws {
        guard data.count <= AdventurePortraitImage.maximumResult else { throw PortraitIssue.rendering }
        var folder = directory(for: profile)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        try data.write(to: file(for: profile), options: [.atomic, .completeFileProtection])
    }

    static func delete(for profile: UUID) throws {
        do {
            try FileManager.default.removeItem(at: file(for: profile))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }
}

private enum PortraitIssue: LocalizedError {
    case unreadable, tooLarge, oneFace, faceTooSmall, rendering, aiUnavailable

    var errorDescription: String? {
        switch self {
        case .unreadable: "暂时无法读取照片。请试试另一张。"
        case .tooLarge: "这张照片太大，请选一张小于 24 MB 的照片。"
        case .oneFace: "请选择一张只有一位人物、脸部清晰可见的照片。"
        case .faceTooSmall: "脸部在照片里太小。请选一张更近的单人照。"
        case .rendering: "暂时没能完成头像。可以重试，也可以继续用默认角色。"
        case .aiUnavailable: "这台设备暂时无法生成 AI 插画。可改用本机漫画滤镜。"
        }
    }
}

private enum AdventurePortraitImage {
    static let maximumResult = 2_000_000

    // Normalize orientation and crop the selected face entirely in memory.
    static func prepare(_ data: Data) throws -> Data {
        guard data.count <= 24_000_000 else { throw PortraitIssue.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 960
              ] as CFDictionary) else { throw PortraitIssue.unreadable }

        try Task.checkCancellation()
        let faces = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: photo, options: [:]).perform([faces])
        guard let results = faces.results, results.count == 1, let face = results.first?.boundingBox else {
            throw PortraitIssue.oneFace
        }
        let width = CGFloat(photo.width)
        let height = CGFloat(photo.height)
        let faceSize = max(face.width * width, face.height * height)
        guard faceSize >= 60 else { throw PortraitIssue.faceTooSmall }
        let length = min(width, height, faceSize * 1.85)
        let x = min(width - length, max(0, face.midX * width - length / 2))
        let y = min(height - length, max(0, (1 - face.midY) * height - length / 2))
        let crop = CGRect(x: x, y: y, width: length, height: length).integral
        guard let faceImage = photo.cropping(to: crop) else { throw PortraitIssue.unreadable }
        try Task.checkCancellation()
        return try encodeSquare(faceImage, edge: 640)
    }

    @MainActor
    static func aiPortrait(from input: Data) async throws -> Data {
        // TODO(real-device): Verify Apple Intelligence image-reference generation with a permitted test portrait.
        guard ImagePlaygroundViewController.isAvailable else { throw PortraitIssue.aiUnavailable }
        let creator = try await ImageCreator()
        guard creator.availableStyles.contains(.illustration) else { throw PortraitIssue.aiUnavailable }
        let source = try decode(input)
        let concepts: [ImagePlaygroundConcept] = [
            .image(source),
            .text("A cheerful chibi illustrated character avatar based on this portrait. Centered head and shoulders, clean soft shapes, gentle smile, simple pastel background, child-friendly clothes, no text.")
        ]
        for try await image in creator.images(for: concepts, style: .illustration, limit: 1) {
            try Task.checkCancellation()
            return try encodeSquare(image.cgImage, edge: 512)
        }
        throw PortraitIssue.rendering
    }

    static func comicPortrait(from input: Data) throws -> Data {
        let original = CIImage(cgImage: try decode(input))
        let filtered = original
            .applyingFilter("CIComicEffect")
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.86])
        guard let rendered = CIContext().createCGImage(filtered, from: original.extent) else {
            throw PortraitIssue.rendering
        }
        try Task.checkCancellation()
        return try encodeSquare(rendered, edge: 512)
    }

    private static func decode(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw PortraitIssue.unreadable }
        return image
    }

    private static func encodeSquare(_ image: CGImage, edge: Int) throws -> Data {
        let size = CGFloat(edge)
        let factor = max(size / CGFloat(image.width), size / CGFloat(image.height))
        let width = CGFloat(image.width) * factor
        let height = CGFloat(image.height) * factor
        guard let canvas = CGContext(data: nil, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw PortraitIssue.rendering
        }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: (size - width) / 2, y: (size - height) / 2, width: width, height: height))
        let output = NSMutableData()
        guard let pixels = canvas.makeImage(),
              let encoder = CGImageDestinationCreateWithData(output as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw PortraitIssue.rendering
        }
        // Re-encode pixels only, without EXIF, library references, or original filenames.
        CGImageDestinationAddImage(encoder, pixels, nil)
        guard CGImageDestinationFinalize(encoder), output.length <= maximumResult else { throw PortraitIssue.rendering }
        return output as Data
    }
}

struct AdventurePortraitBadge: View {
    let profile: UUID?
    let avatar: AdventureAvatar
    let size: CGFloat
    var apron = false

    @State private var loadedProfile: UUID?
    @State private var portrait: UIImage?

    init(profile: UUID?, avatar: AdventureAvatar, size: CGFloat, apron: Bool = false) {
        self.profile = profile
        self.avatar = avatar
        self.size = size
        self.apron = apron
    }

    var body: some View {
        Group {
            if loadedProfile == profile, let portrait {
                Image(uiImage: portrait)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(.circle)
                    .privacySensitive()
                    .overlay {
                        Circle().strokeBorder(.white.opacity(0.85), lineWidth: max(1, size / 28))
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if apron {
                            Image(systemName: "star.fill")
                                .font(.system(size: size * 0.17, weight: .semibold))
                                .foregroundStyle(.brown)
                                .padding(size * 0.07)
                                .background(.yellow, in: .circle)
                        }
                    }
            } else {
                AdventureAvatarBadge(avatar: avatar, size: size, apron: apron)
            }
        }
        .accessibilityHidden(true)
        .task(id: profile) {
            portrait = profile.flatMap { AdventurePortraitDisk.portrait(for: $0) }
            loadedProfile = profile
        }
    }
}

struct AdventurePortraitSettings: View {
    let profile: UUID
    let onChange: () -> Void

    @EnvironmentObject private var parent: ParentSession
    @Environment(\.scenePhase) private var scene
    @State private var confirmedPermission = false
    @State private var selected: PhotosPickerItem?
    @State private var face: Data?
    @State private var current: UIImage?
    @State private var preview: Preview?
    @State private var message: String?
    @State private var job: Task<Void, Never>?
    @State private var timeout: Task<Void, Never>?
    @State private var operation: UUID?
    @State private var confirmDelete = false

    private struct Preview {
        let data: Data
        let label: String
    }

    init(profile: UUID, onChange: @escaping () -> Void) {
        self.profile = profile
        self.onChange = onChange
    }

    var body: some View {
        Form {
            if let current {
                Section("现在使用") {
                    avatarPreview(current)
                    Button("删除照片形象，恢复默认角色", role: .destructive) { confirmDelete = true }
                }
            }
            Section {
                Toggle("我有权使用这张单人照", isOn: $confirmedPermission)
                PhotosPicker(selection: $selected, matching: .images) {
                    Label(face == nil ? "从照片图库选择" : "换一张照片", systemImage: "photo")
                }
                .disabled(!confirmedPermission || job != nil || !parent.isOpen)
            } header: {
                Text("选择照片")
            } footer: {
                Text("处理在本机完成。原照和未确认的候选图只用于本次预览。保存成品不会改变学习记录。")
            }
            if face != nil {
                Section("生成形象") {
                    if ImagePlaygroundViewController.isAvailable {
                        Button("生成 AI 插画", systemImage: "sparkles") { render(useAI: true) }
                    }
                    Button("应用本机漫画滤镜", systemImage: "paintpalette") { render(useAI: false) }
                    Button("放弃这张照片") { clearWork(); message = nil }
                }
                .disabled(job != nil)
            }
            if let preview, let image = UIImage(data: preview.data) {
                Section("确认形象") {
                    avatarPreview(image)
                    Text(preview.label).font(.footnote).foregroundStyle(.secondary)
                    Button("使用这张头像", systemImage: "checkmark.circle.fill") { save(preview) }
                    Button("放弃预览", role: .cancel) { self.preview = nil }
                }
                .disabled(job != nil)
            }
            if job != nil {
                Section {
                    ProgressView()
                    Button("取消") { clearWork(); message = nil }
                }
            }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("照片形象")
        .privacySensitive()
        .onAppear { current = AdventurePortraitDisk.portrait(for: profile) }
        .onChange(of: selected) { _, item in
            if let item { load(item) }
        }
        .onChange(of: confirmedPermission) { _, allowed in
            if !allowed { clearWork() }
        }
        .onChange(of: parent.isOpen) { _, allowed in
            if !allowed { clearWork(); confirmedPermission = false }
        }
        .onChange(of: scene) { _, phase in
            if phase == .background { clearWork(); confirmedPermission = false }
        }
        .onDisappear { clearWork(); confirmedPermission = false }
        .alert("恢复默认角色？", isPresented: $confirmDelete) {
            Button("删除本机形象", role: .destructive) { delete() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这会删除保存的照片形象。相册里的原照和学习记录继续保留。")
        }
    }

    private func avatarPreview(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 144, height: 144)
            .clipShape(.circle)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("主人公形象预览")
    }

    private func guardParent() -> Bool {
        parent.refresh()
        return parent.isOpen && scene != .background
    }

    private func load(_ item: PhotosPickerItem) {
        clearWork(keepPickerSelection: true)
        guard guardParent(), confirmedPermission else {
            selected = nil
            return
        }
        perform { token in
            defer {
                if self.operation == token { self.selected = nil }
            }
            guard let data = try await item.loadTransferable(type: Data.self) else { throw PortraitIssue.unreadable }
            try self.ensureCurrent(token)
            let worker = Task.detached(priority: .userInitiated) { try AdventurePortraitImage.prepare(data) }
            let face = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                             onCancel: { worker.cancel() })
            try self.ensureCurrent(token)
            self.face = face
        }
    }

    private static let log = Logger(subsystem: "app.leveltales", category: "Portrait")

    private func render(useAI: Bool) {
        guard guardParent(), confirmedPermission, let face, job == nil else { return }
        preview = nil
        let started = ContinuousClock.now
        let mode = useAI ? "ai" : "comic"
        perform(onTimeout: useAI ? { render(useAI: false) } : nil) { token in
            let data: Data
            let label: String
            if useAI {
                do {
                    data = try await AdventurePortraitImage.aiPortrait(from: face)
                    label = "Apple 智能生成 · 请审核后使用"
                } catch {
                    try self.ensureCurrent(token)
                    Self.log.notice("AI portrait failed; applying local comic filter")
                    data = try await self.renderComic(from: face)
                    label = "本机漫画滤镜 · 请审核后使用"
                }
            } else {
                data = try await self.renderComic(from: face)
                label = "本机漫画滤镜 · 请审核后使用"
            }
            try self.ensureCurrent(token)
            self.preview = Preview(data: data, label: label)
            let elapsed = String(describing: started.duration(to: .now))
            Self.log.info("Portrait completed mode=\(mode, privacy: .public) elapsed=\(elapsed, privacy: .public)")
        }
    }

    private func renderComic(from face: Data) async throws -> Data {
        let worker = Task.detached(priority: .userInitiated) { try AdventurePortraitImage.comicPortrait(from: face) }
        return try await withTaskCancellationHandler(operation: { try await worker.value },
                                                    onCancel: { worker.cancel() })
    }

    private func perform(onTimeout: (() -> Void)? = nil, _ action: @escaping @MainActor (UUID) async throws -> Void) {
        let token = UUID()
        operation = token
        message = nil
        job = Task { @MainActor in
            do {
                try await action(token)
            } catch {
                if operation == token && !Task.isCancelled {
                    Self.log.notice("Portrait processing failed")
                    message = (error as? PortraitIssue)?.errorDescription ?? PortraitIssue.rendering.errorDescription
                }
            }
            if operation == token {
                operation = nil
                job = nil
                timeout?.cancel()
                timeout = nil
            }
        }
        timeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(45))
            guard !Task.isCancelled, operation == token else { return }
            Self.log.notice("Portrait processing timed out")
            if let onTimeout {
                operation = nil
                job?.cancel()
                job = nil
                timeout = nil
                onTimeout()
            } else {
                clearWork()
                message = "本次处理超时，请重新选择照片再试。"
            }
        }
    }

    private func ensureCurrent(_ token: UUID) throws {
        try Task.checkCancellation()
        guard operation == token, guardParent(), confirmedPermission else { throw CancellationError() }
    }

    private func save(_ preview: Preview) {
        guard guardParent(), confirmedPermission else { return }
        do {
            try AdventurePortraitDisk.save(preview.data, for: profile)
            current = AdventurePortraitDisk.portrait(for: profile)
            clearWork()
            confirmedPermission = false
            message = "主人公形象已更新。"
            onChange()
        } catch {
            message = "暂时无法保存；请检查本机储存空间后重试。"
        }
    }

    private func delete() {
        guard guardParent() else { return }
        do {
            try AdventurePortraitDisk.delete(for: profile)
            clearWork()
            confirmedPermission = false
            current = nil
            message = "已恢复默认角色。"
            onChange()
        } catch {
            message = "暂时无法删除形象，请重试。"
        }
    }

    private func clearWork(keepPickerSelection: Bool = false) {
        operation = nil
        job?.cancel()
        job = nil
        timeout?.cancel()
        timeout = nil
        if !keepPickerSelection { selected = nil }
        preview = nil
        face = nil
    }
}
