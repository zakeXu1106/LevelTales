import Foundation
import Observation

@MainActor
protocol StoryProvider {
    var isAvailable: Bool { get }

    func supports(_ language: StoryLanguage) -> Bool
    func makeOutline(for brief: StoryBrief) async throws -> String
    func makeText(for brief: StoryBrief, outline: String) async throws -> StoryText
}

@MainActor
protocol StoryContentSafetyChecker {
    func checkTheme(_ brief: StoryBrief) async throws
    func checkForChildren(_ text: StoryText, brief: StoryBrief, outline: String) async throws
}

@MainActor
protocol StoryDraftRepository {
    func load() throws -> [StoryDraft]
    func save(_ draft: StoryDraft) throws
}

@MainActor
@Observable
final class StoryWorkspace {
    private(set) var draft: StoryDraft
    private(set) var drafts: [StoryDraft]
    private(set) var running: StoryOperation?
    private(set) var message: String?
    private let repository: any StoryDraftRepository
    private let provider: any StoryProvider
    private let safety: any StoryContentSafetyChecker
    private var attempt: UUID?

    init(repository: any StoryDraftRepository, provider: any StoryProvider,
         safety: any StoryContentSafetyChecker, age: Int?) throws {
        self.repository = repository
        self.provider = provider
        self.safety = safety
        let saved = try repository.load()
        drafts = saved
        draft = saved.first ?? StoryDraft(age: age.map(StoryAgeBand.init(months:)))
    }

    func open(_ selected: StoryDraft) {
        guard running == nil else { return }
        draft = selected
        message = nil
    }

    func newDraft(age: Int?) {
        open(StoryDraft(age: age.map(StoryAgeBand.init(months:))))
    }

    @discardableResult
    private func save(_ value: StoryDraft) -> Bool {
        do {
            try repository.save(value)
            draft = value
            drafts.removeAll { $0.bookID == value.bookID }
            drafts.insert(value, at: 0)
            message = nil
            return true
        } catch {
            message = "草稿保存失败，请检查设备空间并重试。"
            return false
        }
    }

    func edit(_ change: (inout StoryDraft) -> Void) {
        guard running == nil else { return }
        var value = draft
        change(&value)
        if value != draft { save(value) }
    }

    func pause() {
        attempt = nil
        running = nil
    }

    func run(_ operation: StoryOperation) async {
        guard running == nil else { return }
        let token = UUID()
        attempt = token
        running = operation
        var snapshot = draft
        snapshot.pending = operation
        defer {
            if attempt == token { pause() }
        }
        guard save(snapshot) else { return }
        do {
            try StorySafety.checkBrief(snapshot.brief)
            guard provider.isAvailable else { throw StoryIssue.unavailable }
            guard provider.supports(snapshot.brief.language) else { throw StoryIssue.unsupportedLanguage }
            switch operation {
            case .outline:
                try await safety.checkTheme(snapshot.brief)
                guard attempt == token, !Task.isCancelled else { return }
                let outline = try await provider.makeOutline(for: snapshot.brief)
                guard attempt == token, !Task.isCancelled else { return }
                try StorySafety.checkOutline(outline)
                snapshot.updateOutline(outline)
            case .pages:
                try StorySafety.checkOutline(snapshot.outline)
                let text = try await provider.makeText(for: snapshot.brief, outline: snapshot.outline)
                guard attempt == token, !Task.isCancelled else { return }
                try StorySafety.checkText(text, brief: snapshot.brief)
                snapshot.updateText(text)
                snapshot.pending = .safety
                guard save(snapshot) else { return }
                running = .safety
                fallthrough
            case .safety:
                guard let text = snapshot.text else { throw StoryIssue.invalidStructure }
                try StorySafety.checkOutline(snapshot.outline)
                try StorySafety.checkText(text, brief: snapshot.brief)
                try await safety.checkForChildren(text, brief: snapshot.brief, outline: snapshot.outline)
                guard attempt == token, !Task.isCancelled else { return }
                snapshot.recordSafety(for: snapshot.versionID)
            }
            snapshot.pending = nil
            save(snapshot)
        } catch {
            guard attempt == token, !Task.isCancelled else { return }
            message = (error as? StoryIssue)?.localizedDescription ?? "设备端生成中断。可以继续本次任务或修改草稿。"
        }
    }

    func approve(version: UUID, publish: (StoryDraft) throws -> Void) {
        guard running == nil else { return }
        do {
            var value = draft
            guard let text = value.text else { throw StoryIssue.reviewRequired }
            try StorySafety.checkText(text, brief: value.brief)
            try value.approve(version)
            try publish(value)
            save(value)
        } catch {
            message = error.localizedDescription
        }
    }
}
