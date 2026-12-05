import Combine
import SwiftUI
import AVFoundation
import AVKit
import UIKit

@MainActor
struct LibraryReaderView: View {
    @ObservedObject var store: LibraryStore
    let initialBook: LibraryBook
    var scope: String?
    var canNarrate: Bool
    let autoplay: Bool
    let following: [UUID]
    let initialEdition: String?
    let deviceOnly: Bool
    let bedtimeMinutes: Int?
    @State private var ritualFinished = false
    @State private var ritualGreeted = false
    @State private var goodnightClip: Data?
    @State private var coverageStart: Double?
    @State private var coverageFromSpeech = false
    @State private var goodnightAudio = FamilyPageAudio()
    @State private var goodnightDevice = DevicePageNarrator()
    @State private var didAutoplay = false
    @State private var queuedBook: LibraryBook?
    @State private var queue = ReadAlongQueue()
    @AppStorage(ReadAlongPlaybackRate.key) private var storedRate = ReadAlongPlaybackRate.normal.rawValue
    @State private var temporaryNarration = false
    @State private var temporaryBuiltIn: UUID?
    @State private var narrationDownload: Task<Void, Never>?
    @State private var narrationDownloadMessage: String?
    private var playbackSpeed: Double { readAlong ? ReadAlongPlaybackRate.allowed(storedRate) : 1 }
    @State private var bedtimeScreen = false
    @State private var sleepMinutes = 0
    @State private var sleepDeadline: ContinuousClock.Instant?
    @State private var highlightedSentence: Int?
    @State private var familySentenceStarts: [Double] = []
    private var book: LibraryBook { queuedBook ?? initialBook }
    private var readAlong: Bool { !ProductScope.current.learningEnabled }

    init(store: LibraryStore, book: LibraryBook, scope: String? = nil, canNarrate: Bool = true,
         autoplay: Bool = false, following: [UUID] = [],
         initialEdition: String? = nil, deviceOnly: Bool = false, bedtimeMinutes: Int? = nil) {
        self.store = store
        self.initialBook = book
        self.scope = scope
        self.canNarrate = canNarrate
        self.autoplay = autoplay
        self.following = following
        self.initialEdition = initialEdition
        self.deviceOnly = deviceOnly
        self.bedtimeMinutes = bedtimeMinutes
    }
    @State private var selectedEdition: String?
    @State private var resumeSentence: Int?
    @State private var listeningStarted: ContinuousClock.Instant?
    private let listeningBudget = ReadAlongListeningBudget(preferences: .standard)
    @State private var narrations: [FamilyVoiceClient.Narration] = []
    @State private var hasChosenNarration = false
    @State private var autoFlip = !ProductScope.current.learningEnabled
    @State private var sleepMode = false
    @State private var audioError: String?
    @State private var cachedPlaybackEdition: String?
    @State private var playback: Task<Void, Never>?
    @State private var playbackID: UUID?
    @State private var familyAudio = FamilyPageAudio()
    @State private var deviceAudio = DevicePageNarrator()
    @State private var nowPlaying = BedtimeNowPlaying()
    @State private var sleepPlayback = SleepPlaybackState()
    @State private var audioDuration: Double?
    @State private var speechIndex = 0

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

    private var hasCatalogAccess: Bool {
        !readAlong || ReadAlongCatalogAccess.permits(book.versionID, bundled: book.isOriginalReadAlong,
                                                    signedIn: client.catalogSignedIn)
    }

    private var canRead: Bool {
        hasCatalogAccess && book.pages.indices.contains(page) && (phase == .active || sleepMode) &&
            (scope == nil || (scope == client.libraryScope && verified == page))
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    private var readerTheme: SproutTheme { sleepMode ? .bedtime : .day }

    private var pageLayout: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
    }

    var body: some View {
        readerLifecycle
        .overlay {
            if ritualFinished { goodnightPage }
            else if bedtimeScreen && sleepMode { bedtimeDisplay }
        }
        .toolbar((bedtimeScreen && sleepMode) || ritualFinished ? .hidden : .visible, for: .navigationBar)
        .navigationTitle("共读")
        .navigationBarTitleDisplayMode(.inline)
        .background {
            if readAlong { readerTheme.background.ignoresSafeArea() }
        }
        .environment(\.sproutTheme, readerTheme)
        .toolbarColorScheme(sleepMode ? .dark : nil, for: .navigationBar)
        .environment(\.colorScheme, sleepMode ? .dark : colorScheme)
    }

    private var readerLifecycle: some View {
        readerNotifications
        .onAppear {
            visit = store.open(book, scope: scope)
            page = min(max(visit?.page ?? 0, 0), max(0, book.pages.count - 1))
            if let visit, let edition = visit.narrationEdition, visit.position > 0 {
                savedAudio = (edition, page, visit.position)
            }
            position = visit?.narrationEdition == nil ? (visit?.position ?? 0) : 0
            if readAlong, let visit, visit.narrationEdition == nil, visit.position > 0 || visit.page > 0 {
                hasChosenNarration = true
            }
        }
        .task { await autoplayOnce() }
        .onDisappear {
            narrationDownload?.cancel()
            narrationDownload = nil
            stopGoodnightAudio()
            stopAudio()
            nowPlaying.disconnect()
            save()
        }
        .onChange(of: hasCatalogAccess) { _, allowed in
            if !allowed { stopGoodnightAudio(); stopAudio(); nowPlaying.disconnect(); bedtimeScreen = false }
        }
        .onChange(of: playbackSpeed) { configurePlaybackSpeed() }
        .onChange(of: phase) { _, new in
            if new != .active && !sleepMode && !readAlong { stopAudio(); save(); verified = nil }
        }
        .onChange(of: client.editionChange) {
            goodnightClip = nil
            stopGoodnightAudio()
            if let edition = cachedPlaybackEdition, client.cachedPage(edition: edition, page: page + 1) == nil {
                stopAudio()
                audioError = "家庭旁白已停用，请改用设备朗读。"
            }
        }
        .onChange(of: client.generation) {
            goodnightClip = nil
            stopGoodnightAudio()
            stopAudio()
            nowPlaying.disconnect()
            sleepMode = false
            selectedEdition = nil
            narrations = []
            hasChosenNarration = false
            savedAudio = nil
            position = 0
            audioDuration = nil
            speechIndex = 0
        }
    }

    private func autoplayOnce() async {
        guard autoplay, !didAutoplay else { return }
        didAutoplay = true
        for version in following { queue.add(version) }
        SproutFeedback.shared.stopPrompt()
        let preferred = store.family.flatMap { ReadAlongLocalPreferences(profile: $0.profileID).narration(for: book.versionID) }
        let candidate = initialEdition ?? preferred ?? visit?.narrationEdition
        if deviceOnly || candidate == "device" {
            hasChosenNarration = true
            selectedEdition = nil
        } else if let candidate {
            await refreshNarrations()
            selectedEdition = narrations.first { $0.editionId == candidate }?.editionId
            if selectedEdition == savedAudio?.edition, let savedAudio { position = savedAudio.position }
            hasChosenNarration = true
        } else {
            hasChosenNarration = true
        }
        guard !Task.isCancelled else { return }
        if let bedtimeMinutes {
            sleepMode = true
            sleepMinutes = bedtimeMinutes
            sleepDeadline = bedtimeMinutes > 0 ? .now.advanced(by: .seconds(bedtimeMinutes * 60)) : nil
        }
        startAudio()
        if bedtimeMinutes != nil && playback != nil {
            withAnimation(.easeIn(duration: 0.6)) { bedtimeScreen = true }
        }
        if selectedEdition == nil && initialEdition != nil && !deviceOnly {
            audioError = "这位家人的旁白暂时不可用，已切换到设备朗读。"
        }
    }

    private var readerNotifications: some View {
        readerContent
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { note in
            if let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               let event = AVAudioSession.InterruptionType(rawValue: raw) {
                switch event {
                case .began:
                    sleepPlayback.interruptionBegan()
                    stopGoodnightAudio()
                    pauseAudio()
                case .ended:
                    sleepPlayback.interruptionEnded()
                    updateLockScreen(force: true)
                @unknown default: break
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)) { note in
            if note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ==
                AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                stopGoodnightAudio()
                pauseAudio()
            }
        }
    }

    private var readerContent: some View {
        ScrollView {
            if !hasCatalogAccess {
                SproutMessage(text: ReadAlongCatalogAccess.previewMessage)
                ParentAccessLink("使用 Apple 登录", systemImage: "person.crop.circle.fill") { FamilySignInView() }
            } else if canRead {
                readerPage
            } else if let problem {
                ContentUnavailableView {
                    Label("暂时无法打开", systemImage: "book.closed")
                } description: {
                    Text(problem)
                } actions: {
                    Button("重新检查") { retry += 1 }
                }
            } else {
                SproutMessage(text: "正在打开绘本", pose: .holdBook, loading: true)
            }
        }
        .task(id: readKey) { await monitorAccessAndProgress() }
        .task(id: narrationKey) { await refreshNarrations() }
        .task(id: cachedPlaybackEdition) { await monitorCachedPlayback() }
        .task(id: listeningStarted != nil) { await monitorListeningBudget() }
        .task(id: sleepDeadline) { await runSleepTimer() }
    }

    private func monitorListeningBudget() async {
        guard readAlong else { return }
        while listeningStarted != nil {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            if !recordListening() {
                pauseAudio()
                nowPlaying.disconnect()
                audioError = "今天的收听时间已用完。家长可在收听设置中调整。"
                return
            }
        }
    }

    private var readerPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            if readAlong && canNarrate && selectedEdition == nil { defaultNarrationStatus }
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
                if readAlong { sentenceDisplay } else {
                    Text(book.pages[page]).font(.system(.title2, design: .serif))
                }
                if (store.ageMonths ?? book.minAgeMonths) < 24 {
                    Text("家长可以放下屏幕，抱着宝宝轻声讲这一页。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if canNarrate { narrationControls }
            if readAlong && scope == nil && !sleepMode {
                NavigationLink {
                    ReadAlongCoReading(store: store, book: book, startingPage: page)
                } label: {
                    Label("亲子共读", systemImage: "heart.fill").frame(minHeight: 48)
                }
                .simultaneousGesture(TapGesture().onEnded { pauseAudio() })
            }
            pageControls
            if let message = store.message { Text(message).foregroundStyle(.red) }
        }
        .padding()
        .foregroundStyle(readAlong ? readerTheme.ink : Color.primary)
        .frame(maxWidth: 560)
    }

    private var pageControls: some View {
        pageLayout {
            Button("上一页", systemImage: "arrow.left") { movePage(by: -1) }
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
                Button("下一页", systemImage: "arrow.right") { movePage(by: 1) }
                    .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
            }
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    private var readKey: String {
        "\(page)|\(retry)|\(phase == .active || sleepMode)|\(client.generation)|\(client.libraryScope ?? "")"
    }

    private var narrationKey: String {
        "\(book.versionID)|\(client.generation)|\(client.editionChange)|\(client.connected)|\(phase == .active)"
    }

    private var narrationBook: VoiceBook {
        VoiceBook(id: book.id, versionID: book.versionID, title: book.title, locale: book.language,
                  ageMonths: book.minAgeMonths, pages: book.pages, isTemplate: book.featured || scope != nil)
    }

    private var currentSentences: [String] {
        if let entry = ReadAlongBook.title(book.versionID), entry.pages.indices.contains(page) {
            return entry.pages[page].sentences
        }
        return ReadAlongTimeline.sentences(book.pages[page])
    }

    private var sentenceDisplay: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(currentSentences.enumerated()), id: \.offset) { index, text in
                Text(text)
                    .font(.system(.title2, design: .serif))
                    .padding(.vertical, 3)
                    .padding(.horizontal, 6)
                    .background(highlightedSentence == index ? readerTheme.star.opacity(0.38) : .clear,
                                in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }

    private var readAlongControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("旁白语速 " + playbackSpeed.formatted(.number.precision(.fractionLength(1))) + "×")
                .font(SproutTheme.meta)
            AirPlayRouteControl().frame(width: 44, height: 44).accessibilityLabel("AirPlay")
            Menu("跳到第几页", systemImage: "list.number") {
                ForEach(book.pages.indices, id: \.self) { index in
                    Button("第 \(index + 1) 页") { seek(to: index) }
                }
            }
            if scope == nil {
                Menu("播放列表（\(queue.editions.count)）", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    let candidates = store.playableReadAlongBooks(signedIn: client.catalogSignedIn).filter {
                        $0.versionID != book.versionID && ($0.shelvedAt != nil || ReadAlongBook.title($0.versionID) != nil)
                    }
                    ForEach(candidates, id: \.versionID) { item in
                        Button("接下来播放 · \(item.title)") { queue.add(item.versionID) }
                            .disabled(queue.editions.contains(item.versionID))
                    }
                }
            }
            if sleepMode {
                Picker("睡眠定时", selection: $sleepMinutes) {
                    Text("关闭").tag(0)
                    ForEach([15, 30, 45], id: \.self) { Text("\($0) 分钟").tag($0) }
                }
                .onChange(of: sleepMinutes) {
                    sleepDeadline = sleepMinutes > 0 ? .now.advanced(by: .seconds(sleepMinutes * 60)) : nil
                    familyAudio.cancelFade()
                }
            }
        }
    }

    private var goodnightName: String {
        let nickname = store.family?.nickname.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return nickname.isEmpty ? "小朋友" : nickname
    }

    private var goodnightPage: some View {
        SproutMessage(text: "晚安，" + goodnightName, pose: .sleep)
            .foregroundStyle(SproutTheme.bedtime.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SproutTheme.bedtime.background.ignoresSafeArea())
            .overlay(alignment: .topTrailing) {
                Button("关闭", systemImage: "xmark.circle.fill") { dismiss() }
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .frame(width: 48, height: 48)
                    .padding()
            }
    }

    private func sayGoodnight(_ clip: Data?) async {
        guard !Task.isCancelled, !sleepPlayback.interrupted else { return }
        if let clip {
            do { try await goodnightAudio.playClip(clip); return }
            catch is CancellationError { return }
            catch {}
        }
        if book.isOriginalReadAlong && temporaryBuiltIn != book.versionID { return }
        try? await goodnightDevice.speak("晚安，" + goodnightName, language: "zh-CN", volume: 0.25)
    }

    private func stopGoodnightAudio() {
        goodnightAudio.stop()
        goodnightDevice.stop()
    }

    private var bedtimeDisplay: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 10) {
                Text(book.title).font(.title3.weight(.medium))
                if temporaryNarration {
                    Text(ReadAlongApprovedAudio.fallbackTitle).font(SproutTheme.meta)
                }
                if let deadline = sleepDeadline {
                    let seconds = max(0, ContinuousClock.now.duration(to: deadline).components.seconds)
                    Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
                        .font(.callout.monospacedDigit())
                        .accessibilityLabel("定时剩余 \(seconds) 秒")
                }
            }
            .foregroundStyle(.white.opacity(0.6))
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        }
        .background { Color.black.ignoresSafeArea() }
        .transition(.opacity)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation { bedtimeScreen = false } }
        .accessibilityAction(named: Text("显示睡前播放控制")) { withAnimation { bedtimeScreen = false } }
    }

    private func runSleepTimer() async {
        guard let deadline = sleepDeadline else { return }
        do {
            try await Task.sleep(until: deadline.advanced(by: .seconds(-SleepPlaybackState.fadeSeconds)), clock: .continuous)
            guard sleepDeadline == deadline else { return }
            let remaining = ContinuousClock.now.duration(to: deadline).components
            familyAudio.fadeOut(over: max(0, Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18))
            try await Task.sleep(until: deadline, clock: .continuous)
            guard sleepDeadline == deadline else { return }
            pauseAudio()
            nowPlaying.disconnect()
            sleepMinutes = 0
            sleepDeadline = nil
            if bedtimeMinutes != nil { ritualFinished = true }
        } catch is CancellationError {} catch {}
    }

    private var narrationControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            if readAlong || !narrations.isEmpty { familyNarrationPicker }
            if readAlong { readAlongControls }
            if !sleepMode { Toggle("播完自动翻页", isOn: $autoFlip) }
            if bedtimeMinutes != nil {
                Button("结束睡前播放", systemImage: "xmark.circle.fill") {
                    stopAudio()
                    nowPlaying.disconnect()
                    sleepDeadline = nil
                    ritualFinished = true
                }.buttonStyle(ReadAlongJelly(compact: true))
            } else {
                Button(sleepMode ? "退出睡前模式" : "睡前纯音频", systemImage: sleepMode ? "book" : "moon.stars") {
                    if sleepMode {
                        stopAudio()
                        nowPlaying.disconnect()
                        sleepMode = false
                        bedtimeScreen = false
                        sleepDeadline = nil
                        sleepMinutes = 0
                    }
                    else {
                        stopAudio()
                        sleepMode = true
                    }
                }
                .buttonStyle(SproutButtonStyle(color: .lilac, wide: true))
            }
            Button(playback == nil ? (sleepMode ? "开始睡前播放" : "播放旁白") : "暂停", systemImage: playback == nil ? "play.fill" : "pause.fill") {
                if playback == nil {
                    startAudio()
                    if sleepMode && playback != nil { withAnimation(.easeIn(duration: 1.2)) { bedtimeScreen = true } }
                } else { pauseAudio() }
            }
            .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
            if narrations.contains(where: { $0.editionId == selectedEdition && $0.isFixture }) {
                Text("家庭服务测试音效").font(.caption).foregroundStyle(.secondary)
            }
            if let audioError { SproutMessage(text: audioError) }
        }
    }

    private var familyNarrationPicker: some View {
        // A bound method here can crash Swift 6.2 IR generation for x86_64 simulators.
        let selection = Binding<String?>(
            get: { selectedEdition },
            set: { next in switchNarration(next) }
        )
        return Picker(readAlong ? "全部声音" : "绘本旁白", selection: selection) {
            Text(readAlong ? deviceOptionTitle : "设备朗读").tag(nil as String?)
            ForEach(narrations) { item in Text(item.label).tag(Optional(item.editionId)) }
        }
    }

    private var deviceOptionTitle: String {
        if ReadAlongApprovedAudio.hasEdition(book.approvedNarration) { return ReadAlongApprovedAudio.title }
        return book.isOriginalReadAlong && temporaryBuiltIn != book.versionID
            ? ReadAlongApprovedAudio.missingTitle : ReadAlongApprovedAudio.fallbackTitle
    }

    private func switchNarration(_ next: String?) {
        guard selectedEdition != next else { return }
        let playing = playback != nil
        let sentence = highlightedSentence ?? resumeSentence ?? 0
        stopAudio()
        hasChosenNarration = true
        selectedEdition = next
        resumeSentence = sentence
        position = 0
        audioDuration = nil
        speechIndex = 0
        savedAudio = nil
        if playing { startAudio() }
        else { updateLockScreen(force: true) }
    }

    private func applySentenceResume(starts: [Double]) {
        guard let sentence = resumeSentence else { return }
        position = ReadAlongTimeline.restart(at: sentence, starts: starts)
        if starts.indices.contains(sentence) { resumeSentence = nil }
    }

    private var defaultNarrationStatus: some View {
        VStack(alignment: .leading, spacing: 7) {
            if temporaryNarration || !ReadAlongApprovedAudio.hasEdition(book.approvedNarration) {
                Label(deviceOptionTitle, systemImage: "speaker.wave.2.fill")
                    .font(.subheadline.weight(.semibold))
                if narrationDownload != nil {
                    HStack { ProgressView(); Text("正在下载旁白音频") }
                } else {
                    Button("重新下载旁白音频", systemImage: "arrow.down.circle.fill", action: redownloadNarration)
                        .frame(minHeight: 48)
                }
                if book.isOriginalReadAlong && temporaryBuiltIn != book.versionID {
                    Button("改用临时设备朗读") {
                        temporaryBuiltIn = book.versionID
                        startAudio()
                    }.frame(minHeight: 44)
                }
            }
            if let narrationDownloadMessage { Text(narrationDownloadMessage).font(.footnote) }
        }
    }

    private func redownloadNarration() {
        guard narrationDownload == nil else { return }
        let asset = book.approvedNarration
        let revision = asset.version
        narrationDownloadMessage = nil
        narrationDownload = Task {
            defer { narrationDownload = nil }
            do {
                try await ReadAlongApprovedAudio.download(asset)
                guard revision == book.versionID else { return }
                narrationDownloadMessage = "旁白已下载，下次播放时使用温和女声。"
            } catch is CancellationError {} catch {
                if revision == book.versionID { narrationDownloadMessage = error.localizedDescription }
            }
        }
    }

    private func configurePlaybackSpeed() {
        familyAudio.playbackRate = Float(playbackSpeed)
        deviceAudio.playbackRate = Float(playbackSpeed)
        updateLockScreen(force: true)
    }

    private func refreshNarrations() async {
        guard canNarrate, phase == .active, client.connected, scope == nil || scope == client.libraryScope else { return }
        do {
            let items = try await client.narrations(for: narrationBook)
            try Task.checkCancellation()
            narrations = items
            if !hasChosenNarration && playback == nil {
                let savedDefault = store.family.flatMap {
                    ReadAlongLocalPreferences(profile: $0.profileID).narration(for: book.versionID)
                }
                let preferred = initialEdition ?? savedDefault ?? savedAudio?.edition
                selectedEdition = deviceOnly ? nil : items.first(where: { $0.editionId == preferred })?.editionId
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
                audioError = "家庭旁白已停用，可以改用设备朗读。"
                position = 0
                audioDuration = nil
                speechIndex = 0
                updateLockScreen(force: true)
            }
        } catch is CancellationError {} catch {
            if selectedEdition != nil && !Task.isCancelled { audioError = error.localizedDescription }
        }
    }

    @discardableResult
    private func recordListening(ending: Bool = false) -> Bool {
        guard readAlong, let from = listeningStarted else { return true }
        let now = ContinuousClock.now
        let elapsed = from.duration(to: now).components
        listeningStarted = ending ? nil : now
        return listeningBudget.allowed(seconds: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
    }

    private func startAudio() {
        SproutFeedback.shared.stopPrompt()
        configurePlaybackSpeed()
        if readAlong && !listeningBudget.allowed() {
            audioError = "今天的收听时间已用完。家长可在收听设置中调整。"
            return
        }
        guard hasCatalogAccess, !ritualFinished, playback == nil, canNarrate, book.pages.indices.contains(page),
              phase == .active || sleepMode, scope == nil || scope == client.libraryScope,
              canRead || sleepMode, sleepPlayback.start() else { return }
        let id = UUID()
        let narration = narrations.first { $0.editionId == selectedEdition }
        if narration == nil { savedAudio = nil }
        let bedtime = sleepMode
        let background = bedtime || readAlong
        if sleepDeadline == nil { familyAudio.fadeDeadline = nil }
        playbackID = id
        audioError = nil
        narrationDownloadMessage = nil
        if background && !nowPlaying.isConnected { connectLockScreen() }
        playback = Task {
            defer {
                if playbackID == id {
                    recordListening(ending: true)
                    playback = nil
                    playbackID = nil
                    cachedPlaybackEdition = nil
                    sleepPlayback.stop()
                    updateLockScreen(force: true)
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio)
                try session.setActive(true)
                var edition = narration?.editionId
                if let narration {
                    do {
                        try await client.prepareCachedEdition(narration, for: narrationBook)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        useDeviceNarration()
                        edition = nil
                    }
                }
                if bedtimeMinutes != nil && !ritualGreeted {
                    ritualGreeted = true
                    if let edition {
                        goodnightClip = try? await client.goodnight(edition: edition, page: page + 1)
                    }
                    try Task.checkCancellation()
                    await sayGoodnight(goodnightClip)
                }
                repeat {
                    try Task.checkCancellation()
                    if let scope {
                        let remote = try await OnlineBook.fetch(id: book.id, versionID: book.versionID, scope: scope)
                        guard remote.pages.map(\.text) == book.pages else { throw LibraryError.invalidBook }
                    }
                    let playingPage = page
                    coverageStart = nil
                    if let currentEdition = edition {
                        do {
                            try await playFamilyEdition(currentEdition, playingPage: playingPage, playbackID: id)
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            useDeviceNarration()
                            edition = nil
                        }
                    }
                    if edition == nil {
                        try await playDevice(playingPage: playingPage, playbackID: id)
                    }
                    saveAudioCoverage(completed: true)
                    let hasTime = recordListening(ending: true)
                    try Task.checkCancellation()
                    if !hasTime {
                        audioError = "今天的收听时间已用完。家长可在收听设置中调整。"
                        return
                    }
                    switch sleepPlayback.pageEnd(completed: playingPage, current: page, pageCount: book.pages.count,
                                                 advances: bedtime || autoFlip || !queue.editions.isEmpty) {
                    case .ignore:
                        return
                    case .stop:
                        position = 0
                        speechIndex = 0
                        return
                    case .finish:
                        position = 0
                        speechIndex = 0
                        save(finish: true)
                        if readAlong, scope == nil, let next = queue.next(),
                           let item = store.playableReadAlongBooks(signedIn: client.catalogSignedIn).first(where: { $0.versionID == next }) {
                            queuedBook = item
                            edition = nil
                            selectedEdition = nil
                            narrations = []
                            hasChosenNarration = true
                            goodnightClip = nil
                            temporaryNarration = false
                            resumeSentence = nil
                            if let profile = store.family?.profileID,
                               let preference = ReadAlongLocalPreferences(profile: profile).narration(for: item.versionID),
                               let available = try? await client.narrations(for: item.readAlongVoiceBook),
                               let selected = available.first(where: { $0.editionId == preference }) {
                                do {
                                    try await client.prepareCachedEdition(selected, for: item.readAlongVoiceBook)
                                    narrations = available
                                    selectedEdition = selected.editionId
                                    edition = selected.editionId
                                } catch is CancellationError { throw CancellationError() }
                                catch { useDeviceNarration() }
                            }
                            cachedPlaybackEdition = nil
                            page = 0
                            highlightedSentence = nil
                            audioDuration = nil
                            visit = store.open(item)
                            if background { connectLockScreen(); updateLockScreen(force: true) }
                            continue
                        }
                        sleepDeadline = nil
                        sleepMinutes = 0
                        if background { nowPlaying.disconnect() }
                        if bedtimeMinutes != nil {
                            ritualFinished = true
                            if let edition {
                                goodnightClip = try? await client.goodnight(edition: edition, page: page + 1)
                            } else { goodnightClip = nil }
                            try Task.checkCancellation()
                            await sayGoodnight(goodnightClip)
                        }
                        return
                    case let .advance(next):
                        turn(to: next)
                    }
                } while (phase == .active || background) && playbackID == id
            } catch is CancellationError {} catch {
                if playbackID == id && !Task.isCancelled {
                    audioError = error.localizedDescription
                    bedtimeScreen = false
                }
            }
        }
        updateLockScreen(force: true)
    }

    private func playDevice(playingPage: Int, playbackID id: UUID) async throws {
        let approved = readAlong ? ReadAlongApprovedAudio.track(book.approvedNarration, page: playingPage) : nil
        if readAlong && book.isOriginalReadAlong && approved == nil && temporaryBuiltIn != book.versionID {
            throw VoiceFailure("这本书的预制旁白尚未下载。你可以重新下载，或主动选择临时设备朗读。")
        }
        let temporaryVoice = readAlong && approved == nil ? ReadAlongDeviceAudio.temporaryVoice(locale: book.language) : nil
        var track = approved
        if readAlong { temporaryNarration = approved == nil }
        if track == nil, !readAlong, let entry = ReadAlongBook.title(book.versionID),
           entry.pages.indices.contains(playingPage), let legacy = ReadAlongBook.media(entry.pages[playingPage].audio) {
            track = (legacy, entry.pages[playingPage].starts)
        }
        if track == nil, let profile = store.family?.profileID, scope == nil {
            track = ReadAlongDeviceAudio.track(book: book.id, revision: book.versionID, profile: profile, page: playingPage, voiceID: temporaryVoice)
        }
        if track == nil, sleepMode, scope == nil, let profile = store.family?.profileID {
            let renderer = ReadAlongDeviceAudio()
            try await renderer.prepare(book: book.id, revision: book.versionID, profile: profile,
                                       locale: book.language, pages: book.pages, voiceID: temporaryVoice, pageOnly: playingPage)
            track = ReadAlongDeviceAudio.track(book: book.id, revision: book.versionID, profile: profile,
                                               page: playingPage, voiceID: temporaryVoice)
            guard track != nil else { throw VoiceFailure("睡前旁白还没有准备好，请播放已缓存的绘本。") }
        }

        if approved != nil && coverageFromSpeech && highlightedSentence != nil { resumeSentence = highlightedSentence }
        if let (url, starts) = track {
            applySentenceResume(starts: starts)
            if readAlong { listeningStarted = .now }
            try await familyAudio.playLocal(url: url, from: position) { duration in
                guard playbackID == id, page == playingPage else { return }
                audioDuration = duration
                coverageFromSpeech = false
                coverageStart = position < duration ? position / duration : 0
                updateLockScreen(force: true)
            } progress: { seconds in
                guard playbackID == id, page == playingPage else { return }
                position = seconds
                highlightedSentence = ReadAlongTimeline.sentence(at: seconds, starts: starts)
                updateLockScreen()
            }
            return
        }

        if resumeSentence == nil && position > 0 { resumeSentence = highlightedSentence }
        let text = book.pages[playingPage]
        let sentences = ReadAlongTimeline.sentences(text)
        if let sentence = resumeSentence {
            speechIndex = ReadAlongTimeline.utf16Offset(at: sentence, sentences: sentences, text: text)
            resumeSentence = nil
        }
        if readAlong { listeningStarted = .now }
        coverageFromSpeech = true
        coverageStart = Double(speechIndex) / Double(max(1, text.utf16.count))
        let rate = readAlong && book.language.hasPrefix("zh") ? ReadAlongTemporarySpeech.rate(multiplier: Float(playbackSpeed)) : nil
        try await deviceAudio.speak(text, language: book.language, fromSpeechIndex: speechIndex,
                                    voiceID: temporaryVoice, rate: rate) { offset in
            guard playbackID == id, page == playingPage else { return }
            speechIndex = offset
            let prefix = String(decoding: text.utf16.prefix(offset), as: UTF16.self)
            highlightedSentence = min(max(0, sentences.count - 1), prefix.filter { ".!?。！？".contains($0) }.count)
        }
    }

    private func monitorCachedPlayback() async {
        guard let edition = cachedPlaybackEdition else { return }
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(12))
                let permitted = try await client.narrations(for: narrationBook)
                try Task.checkCancellation()
                guard cachedPlaybackEdition == edition else { return }
                if permitted.contains(where: { $0.editionId == edition }),
                   client.cachedPage(edition: edition, page: page + 1) != nil { continue }
            } catch is CancellationError {
                return
            } catch {
                // An explicit access or verification failure cannot extend the offline lease.
            }
            guard cachedPlaybackEdition == edition else { return }
            stopAudio(pause: true)
            audioError = "家庭旁白无法继续验证，请改用设备朗读。"
            return
        }
    }

    private func playFamilyEdition(_ edition: String, playingPage: Int, playbackID id: UUID) async throws {
        let prepared: (Double) -> Void = { duration in
            guard playbackID == id, page == playingPage else { return }
            if readAlong && listeningStarted == nil { listeningStarted = .now }
            audioDuration = duration
            coverageFromSpeech = false
            coverageStart = position < duration ? position / duration : 0
            updateLockScreen(force: true)
        }
        let progress: (Double) -> Void = { seconds in
            guard playbackID == id, page == playingPage else { return }
            position = seconds
            highlightedSentence = ReadAlongTimeline.sentence(at: seconds, starts: familySentenceStarts)
            updateLockScreen()
        }
        familySentenceStarts = []
        if let local = client.cachedPage(edition: edition, page: playingPage + 1) {
            let starts = client.cachedSentenceStarts(edition: edition, page: playingPage + 1)
            if starts.count == currentSentences.count { familySentenceStarts = starts }
            applySentenceResume(starts: familySentenceStarts)
            cachedPlaybackEdition = edition
            try await familyAudio.playLocal(url: local, from: position, prepared: prepared, progress: progress)
        } else {
            guard cachedPlaybackEdition == nil else { throw VoiceFailure("家庭旁白的离线授权已到期。") }
            try await familyAudio.play(edition: edition, page: playingPage + 1, from: position,
                                       prepared: prepared, progress: progress)
        }
    }

    private func saveAudioCoverage(completed: Bool = false) {
        guard readAlong, scope == nil, let start = coverageStart, book.pages.indices.contains(page),
              let profile = store.family?.profileID else { return }
        coverageStart = nil
        let current = coverageFromSpeech
            ? Double(speechIndex) / Double(max(1, book.pages[page].utf16.count))
            : position / max(0.01, audioDuration ?? 1)
        let end = completed ? 1 : current
        guard end > start else { return }
        let preferences = ReadAlongLocalPreferences(profile: profile)
        var activity = preferences.activity
        let awarded = activity.record(book: book.id, revision: book.versionID, page: page,
                                      pageCount: book.pages.count, from: start, to: end)
        preferences.activity = activity
        if awarded && !sleepMode { SproutFeedback.shared.play(.star) }
    }

    private func useDeviceNarration() {
        saveAudioCoverage()
        cachedPlaybackEdition = nil
        selectedEdition = nil
        position = 0
        audioDuration = nil
        savedAudio = nil
        speechIndex = 0
        audioError = "家庭旁白暂时不可用，已切换到本书默认旁白。"
        updateLockScreen(force: true)
    }

    private func pauseAudio() {
        stopAudio(pause: true)
        save()
    }

    private func stopAudio(pause: Bool = false, keepSession: Bool = false) {
        saveAudioCoverage()
        recordListening(ending: true)
        if pause { sleepPlayback.pause() } else { sleepPlayback.stop() }
        guard playbackID != nil else {
            updateLockScreen(force: true)
            return
        }
        playbackID = nil
        cachedPlaybackEdition = nil
        playback?.cancel()
        playback = nil
        familyAudio.stop()
        deviceAudio.stop()
        if !keepSession { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        updateLockScreen(force: true)
    }

    private func movePage(by delta: Int) {
        guard let next = SleepPlaybackState.adjacentPage(delta, current: page, pageCount: book.pages.count) else { return }
        seek(to: next)
    }

    private func seek(to next: Int) {
        guard book.pages.indices.contains(next), next != page else { return }
        let continuing = (sleepMode || readAlong) && playback != nil
        stopAudio(pause: continuing, keepSession: continuing)
        turn(to: next)
        if continuing { startAudio() }
    }

    private func turn(to next: Int) {
        guard book.pages.indices.contains(next) else { return }
        save()
        verified = nil
        savedAudio = nil
        page = next
        if readAlong && !sleepMode && playback == nil { SproutFeedback.shared.play(.page) }
        highlightedSentence = nil
        resumeSentence = nil
        position = 0
        audioDuration = nil
        speechIndex = 0
        updateLockScreen(force: true)
        if let visit { store.checkpoint(visit, page: next, position: 0, elapsed: 0) }
    }

    private func connectLockScreen() {
        let cover: UIImage?
        if let entry = ReadAlongBook.title(book.versionID), let first = entry.pages.first,
           let url = ReadAlongBook.media(first.art) {
            cover = UIImage(contentsOfFile: url.path)
        } else if scope == nil, let profile = store.family?.profileID {
            let artScope = StoryIllustrationStore.Scope(profile: profile, book: book.id, version: book.versionID)
            cover = StoryIllustrationStore.readAlongImage(page: 1, in: artScope)
                ?? StoryIllustrationStore.approved(in: artScope)?.backgrounds
                .first { $0.page == 0 && $0.reviewed }
                .flatMap { StoryIllustrationStore.image($0, in: artScope) }
        } else {
            cover = nil
        }
        let artwork = cover ?? ImageRenderer(
            content: LibraryIllustration(style: book.art, page: 0).frame(width: 340, height: 200)
        ).uiImage
        nowPlaying.connect(artwork: artwork, play: { startAudio() }, pause: { pauseAudio() },
                           toggle: { if playback == nil { startAudio() } else { pauseAudio() } },
                           previous: { movePage(by: -1) }, next: { movePage(by: 1) })
    }

    private func updateLockScreen(force: Bool = false) {
        guard sleepMode || readAlong else { return }
        nowPlaying.update(title: book.title, page: page, pageCount: book.pages.count, elapsed: position,
                          duration: audioDuration, playing: playback != nil && sleepPlayback.status == .playing,
                          interrupted: sleepPlayback.interrupted, force: force, rate: playbackSpeed)
    }

    @MainActor
    private func monitorAccessAndProgress() async {
        guard phase == .active || sleepMode else { return }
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


private struct AirPlayRouteControl: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        AVRoutePickerView()
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
