import SwiftUI
import AVFoundation

struct LibraryReaderView: View {
    @ObservedObject var store: LibraryStore
    let book: LibraryBook
    var scope: String? = nil
    var canNarrate = true
    @State private var selectedEdition: String?
    @State private var narrations: [FamilyVoiceClient.Narration] = []
    @State private var hasChosenNarration = false
    @State private var autoFlip = false
    @State private var sleepMode = false
    @State private var audioError: String?
    @State private var playback: Task<Void, Never>?
    @State private var playbackID: UUID?
    @State private var familyAudio = FamilyPageAudio()
    @State private var deviceAudio = DevicePageNarrator()

    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var visit: ReadingVisit?
    @State private var savedAudio: (edition: String, page: Int, position: Double)?
    @State private var page = 0
    @State private var position = 0.0
    @State private var started: ContinuousClock.Instant?
    @State private var verified: Int?
    @State private var problem: String?
    @State private var retry = 0

    private var canRead: Bool {
        book.pages.indices.contains(page) && (phase == .active || (sleepMode && playback != nil)) &&
            (scope == nil || (scope == client.libraryScope && verified == page))
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    private var pageLayout: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
    }

    var body: some View {
        ScrollView {
            if canRead {
                VStack(alignment: .leading, spacing: 20) {
                    if sleepMode {
                        Label(book.title, systemImage: "moon.stars.fill")
                            .font(.system(.title2, design: .rounded, weight: .bold))
                        Text("正在使用睡前音频模式").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        StoryPageArtwork(profileID: scope == nil ? store.family?.profileID : nil, bookID: book.id,
                                         versionID: book.versionID, page: page, fallbackStyle: book.art)
                    }
                    Text("第 \(page + 1) 页，共 \(book.pages.count) 页")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if !sleepMode {
                        Text(book.pages[page]).font(.system(.title2, design: .serif))
                        if (store.ageMonths ?? book.minAgeMonths) < 24 {
                            Text("家长可以放下屏幕，抱着宝宝轻声讲这一页。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if canNarrate { narrationControls }
                    pageLayout {
                        Button("上一页", systemImage: "arrow.left") { stopAudio(); turn(to: page - 1) }
                            .buttonStyle(SproutButtonStyle(color: .sky, wide: true))
                            .disabled(page == 0)
                        if page + 1 == book.pages.count {
                            Button("完成共读", systemImage: "star.fill") {
                                stopAudio()
                                save(finish: true)
                                if visit?.finishedAt != nil { dismiss() }
                            }
                            .buttonStyle(SproutButtonStyle(color: .sunshine, wide: true))
                            .disabled(visit == nil)
                        } else {
                            Button("下一页", systemImage: "arrow.right") { stopAudio(); turn(to: page + 1) }
                                .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                        }
                    }
                    if let message = store.message { Text(message).foregroundStyle(.red) }
                }
                .padding()
                .frame(maxWidth: 560)
            } else if let problem {
                ContentUnavailableView {
                    Label("暂时无法打开", systemImage: "book.closed")
                } description: {
                    Text(problem)
                } actions: {
                    Button("重新检查") { retry += 1 }
                }
            } else {
                ProgressView("正在打开绘本").padding()
            }
        }
        .navigationTitle("共读")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            visit = store.open(book, scope: scope)
            page = min(max(visit?.page ?? 0, 0), max(0, book.pages.count - 1))
            if let visit, let edition = visit.narrationEdition, visit.position > 0 {
                savedAudio = (edition, page, visit.position)
            }
            position = 0
        }
        .onDisappear { stopAudio(); save() }
        .onChange(of: phase) { _, new in
            if new != .active && !sleepMode { stopAudio(); save(); verified = nil }
        }
        .onChange(of: client.generation) {
            stopAudio()
            selectedEdition = nil
            narrations = []
            hasChosenNarration = false
            savedAudio = nil
            position = 0
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                stopAudio()
                save()
            }
        }
        .task(id: readKey) { await monitorAccessAndProgress() }
        .task(id: narrationKey) { await refreshNarrations() }
        .background(sleepMode ? Color(red: 0.08, green: 0.10, blue: 0.17) : Color.clear)
        .toolbarColorScheme(sleepMode ? .dark : nil, for: .navigationBar)
        .environment(\.colorScheme, sleepMode ? .dark : colorScheme)
    }

    @Environment(\.colorScheme) private var colorScheme

    private var readKey: String {
        "\(page)|\(retry)|\(phase == .active || sleepMode && playback != nil)|\(client.generation)|\(client.libraryScope ?? "")"
    }

    private var narrationKey: String { "\(client.generation)|\(client.editionChange)|\(client.connected)" }

    private var narrationBook: VoiceBook {
        VoiceBook(id: book.id, versionID: book.versionID, title: book.title, locale: book.language,
                  ageMonths: book.minAgeMonths, pages: book.pages, isTemplate: book.featured || scope != nil)
    }

    private var narrationControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !narrations.isEmpty {
                Picker("绘本旁白", selection: Binding(get: { selectedEdition }, set: { next in
                    stopAudio()
                    hasChosenNarration = true
                    selectedEdition = next
                    position = 0
                    savedAudio = nil
                })) {
                    Text("设备朗读").tag(nil as String?)
                    ForEach(narrations) { item in Text(item.label).tag(Optional(item.editionId)) }
                }
            }
            if !sleepMode { Toggle("播完自动翻页", isOn: $autoFlip) }
            Button(sleepMode ? "退出睡前模式" : "睡前纯音频", systemImage: sleepMode ? "book" : "moon.stars") {
                if sleepMode { stopAudio(); sleepMode = false }
                else {
                    stopAudio()
                    sleepMode = true
                    startAudio()
                }
            }
            .buttonStyle(SproutButtonStyle(color: .lilac, wide: true))
            Button(playback == nil ? "播放旁白" : "暂停", systemImage: playback == nil ? "play.fill" : "pause.fill") {
                if playback == nil { startAudio() } else { stopAudio() }
            }
            .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
            if selectedEdition != nil {
                Text("家庭服务测试音效").font(.caption).foregroundStyle(.secondary)
            }
            if let audioError { Text(audioError).font(.callout).foregroundStyle(.red) }
        }
    }

    private func refreshNarrations() async {
        guard canNarrate, client.connected, scope == nil || scope == client.libraryScope else { return }
        do {
            let items = try await client.narrations(for: narrationBook)
            try Task.checkCancellation()
            narrations = items
            if !hasChosenNarration && playback == nil {
                selectedEdition = savedAudio.flatMap { saved in
                    items.first(where: { $0.editionId == saved.edition })?.editionId
                } ?? items.first?.editionId
                if let savedAudio, savedAudio.edition == selectedEdition, savedAudio.page == page {
                    position = savedAudio.position
                    self.savedAudio = nil
                }
                hasChosenNarration = true
            }
            if let savedAudio, !items.contains(where: { $0.editionId == savedAudio.edition }) {
                self.savedAudio = nil
            }
            if let selectedEdition, !items.contains(where: { $0.editionId == selectedEdition }) {
                stopAudio()
                self.selectedEdition = nil
                position = 0
            }
        } catch is CancellationError {} catch {
            if selectedEdition != nil && !Task.isCancelled { audioError = error.localizedDescription }
        }
    }

    private func startAudio() {
        guard playback == nil, phase == .active, canRead else { return }
        let id = UUID()
        let edition = selectedEdition
        if edition == nil { savedAudio = nil }
        let background = sleepMode
        playbackID = id
        audioError = nil
        playback = Task {
            defer {
                if playbackID == id {
                    playback = nil
                    playbackID = nil
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio)
                try session.setActive(true)
                repeat {
                    try Task.checkCancellation()
                    if let scope {
                        let remote = try await OnlineBook.fetch(id: book.id, versionID: book.versionID, scope: scope)
                        guard remote.pages.map(\.text) == book.pages else { throw LibraryError.invalidBook }
                    }
                    let playingPage = page
                    if let edition {
                        try await familyAudio.play(edition: edition, page: playingPage + 1, from: position) { seconds in
                            if playbackID == id && page == playingPage { position = seconds }
                        }
                    } else {
                        try await deviceAudio.speak(book.pages[playingPage], language: book.language)
                    }
                    try Task.checkCancellation()
                    position = 0
                    guard background || autoFlip else { break }
                    guard book.pages.indices.contains(playingPage + 1) else {
                        save(finish: true)
                        break
                    }
                    turn(to: playingPage + 1)
                } while (phase == .active || background) && playbackID == id
            } catch is CancellationError {} catch {
                if playbackID == id && !Task.isCancelled { audioError = error.localizedDescription }
            }
        }
    }

    private func stopAudio() {
        guard playbackID != nil else { return }
        playbackID = nil
        playback?.cancel()
        playback = nil
        familyAudio.stop()
        deviceAudio.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func turn(to next: Int) {
        guard book.pages.indices.contains(next) else { return }
        save()
        verified = nil
        savedAudio = nil
        page = next
        position = 0
        if let visit { store.checkpoint(visit, page: next, position: 0, elapsed: 0) }
    }

    @MainActor
    private func monitorAccessAndProgress() async {
        guard phase == .active || sleepMode && playback != nil else { return }
        problem = nil
        do {
            repeat {
                if let scope {
                    let latest = try await OnlineBook.fetch(id: book.id, versionID: book.versionID, scope: scope)
                    guard latest.pages.map(\.text) == book.pages else { throw LibraryError.invalidBook }
                    try Task.checkCancellation()
                    verified = page
                }
                if started == nil { started = .now }
                try await Task.sleep(for: .seconds(10))
                try Task.checkCancellation()
                save()
            } while !Task.isCancelled
        } catch {
            guard !Task.isCancelled else { return }
            stopAudio()
            save()
            verified = nil
            problem = error.localizedDescription
        }
    }

    private func save(finish: Bool = false) {
        let now = ContinuousClock.now
        let interval = started?.duration(to: now).components
        started = nil
        guard let visit else { return }
        let elapsed = interval.map { Double($0.seconds) + Double($0.attoseconds) / 1e18 } ?? 0
        store.checkpoint(visit, page: page, position: savedAudio?.position ?? position, elapsed: elapsed,
                         narrationEdition: savedAudio?.edition ?? selectedEdition, finish: finish)
    }
}
