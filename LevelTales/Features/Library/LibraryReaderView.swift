import Combine
import SwiftUI
import AVFoundation
import AVKit
import UIKit
import OSLog

@MainActor
struct LibraryReaderView: View {
    @ObservedObject var store: LibraryStore
    @State private var pendingStar: ReadingReward?
    @State private var starSheet: ReadingReward?
    let initialBook: LibraryBook
    var scope: String?
    var canNarrate: Bool
    let autoplay: Bool
    let following: [UUID]
    let initialEdition: String?
    let restartStory: Bool
    let deviceOnly: Bool
    let bedtimeMinutes: Int?
    let quietBedtime: Bool
    @State private var ritualFinished = false
    @State private var ambience: AVAudioPlayer?
    @State private var coverageStart: Double?
    @State private var coverageFromSpeech = false
    @State private var goodnightAudio = FamilyPageAudio()
    @State private var didAutoplay = false
    @State private var queuedBook: LibraryBook?
    @State private var queue = ReadAlongQueue()
    @AppStorage(ReadAlongPlaybackRate.key) private var storedRate = ReadAlongPlaybackRate.normal.rawValue
    @State private var temporaryNarration = false
    @State private var route: NarrationResolution?
    @State private var nextRoute: NarrationResolution?
    @State private var pageHighlight = false
    @State private var useOriginal = false
    @State private var voiceChosenHere = false
    private var settings: NarratorSettings { .load(owner: client.narrationCacheScope) }
    private var systemAudio: ListeningAudio {
        if useOriginal || !readAlong { return book.listeningAudio }
        return (route ?? book.routedVoice(months: store.ageMonths)).audio
    }
    private static let narrationLog = Logger(subsystem: "LevelTales", category: "narration")
    @State private var temporaryBuiltIn: UUID?
    @State private var directSpeechBook: UUID?
    @State private var approvedPageUnavailable = false
    @State private var narrationDownload: Task<Void, Never>?
    @State private var narrationDownloadMessage: String?
    private var playbackSpeed: Double { readAlong ? ReadAlongPlaybackRate.allowed(storedRate) : 1 }
    @State private var bedtimeScreen = false
    @State private var revealBedtimeOnPlayback = false
    @State private var sleepMinutes = 0
    @State private var sleepDeadline: ContinuousClock.Instant?
    @State private var highlightedSentence: Int?
    @State private var familySentenceStarts: [Double] = []
    private var book: LibraryBook { queuedBook ?? initialBook }
    private var readAlong: Bool { !ProductScope.current.learningEnabled }

    init(store: LibraryStore, book: LibraryBook, scope: String? = nil, canNarrate: Bool = true,
         autoplay: Bool = false, following: [UUID] = [],
         initialEdition: String? = nil, deviceOnly: Bool = false, bedtimeMinutes: Int? = nil,
         quietBedtime: Bool = false, consentToTemporary: Bool = false, restartStory: Bool = false) {
        self.store = store
        self.initialBook = book
        self.scope = scope
        self.canNarrate = canNarrate
        self.autoplay = autoplay
        self.following = following
        self.initialEdition = initialEdition
        self.restartStory = restartStory
        self.deviceOnly = deviceOnly
        self.bedtimeMinutes = bedtimeMinutes
        self.quietBedtime = quietBedtime
        _temporaryBuiltIn = State(initialValue: consentToTemporary ? book.versionID : nil)
        _sleepMode = State(initialValue: bedtimeMinutes != nil)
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
    @State private var familyNarrationBlocked = false
    @State private var preparingAudio = false
    @State private var cachedPlaybackEdition: String?
    @State private var playback: Task<Void, Never>?
    @State private var playbackID: UUID?
    @State private var familyAudio = FamilyPageAudio()
    @State private var deviceAudio = DevicePageNarrator()
    @State private var nowPlaying = BedtimeNowPlaying()
    @State private var sleepPlayback = SleepPlaybackState()
    @State private var audioDuration: Double?
    @State private var offlineNote: String?
    @State private var permissionEnd: Date?
    @State private var fullTimings: [Double]?
    private var remainingText: String? {
        guard let fullTimings, let remaining = ReadAlongTimeline.remaining(
            durations: fullTimings, page: page, position: position, speed: playbackSpeed) else { return nil }
        return String(format: "本书剩余 %d:%02d", remaining / 60, remaining % 60)
    }
    @State private var speechIndex = 0

    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var visit: ReadingVisit?
    @State private var savedAudio: (edition: String, page: Int, position: Double)?
    @State private var page = 0
    @State private var pageAudioDeadline: ContinuousClock.Instant?
    @State private var position = 0.0
    @State private var started: ContinuousClock.Instant?
    @State private var verified: Int?
    @State private var problem: String?
    @State private var retry = 0

    private var hasCatalogAccess: Bool {
        if let owner = book.cloudOwner {
            guard owner == client.narrationCacheScope, store.books.contains(where: { $0.versionID == book.versionID })
            else { return false }
        }
        guard readAlong else { return true }
        return ReadAlongCatalogAccess.permits(book.versionID, bundled: book.isOriginalReadAlong,
                                                    signedIn: client.fullCatalogAccess)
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
        .sheet(item: $starSheet) { item in
            if store.family?.profileID == item.profile { StoryStarSheet(reward: item, store: store) }
        }
        .overlay {
            if ritualFinished { goodnightPage }
            else if bedtimeScreen && sleepMode { bedtimeDisplay }
        }
        .toolbar((bedtimeScreen && sleepMode) || ritualFinished ? .hidden : .visible, for: .navigationBar)
        .navigationTitle(sleepMode ? "睡前播放" : "共读")
        .navigationBarTitleDisplayMode(.inline)
        .background {
            if readAlong { readerTheme.background.ignoresSafeArea() }
        }
        .environment(\.sproutTheme, readerTheme)
        .tint(readAlong ? readerTheme.accent : nil)
        .toolbarColorScheme(sleepMode ? .dark : nil, for: .navigationBar)
        .environment(\.colorScheme, sleepMode ? .dark : colorScheme)
    }

    private var readerLifecycle: some View {
        readerNotifications
        .onAppear {
            if readAlong, route == nil { lockVoice(book.routedVoice(months: store.ageMonths)) }
            visit = store.open(book, scope: scope)
            if restartStory && !hasChosenNarration {
                page = 0
                position = 0
                savedAudio = nil
            } else {
                page = min(max(visit?.page ?? 0, 0), max(0, book.pages.count - 1))
                if let visit, let edition = visit.narrationEdition, visit.position > 0 {
                    savedAudio = (edition, page, visit.position)
                }
                position = visit?.narrationEdition == nil ? (visit?.position ?? 0) : 0
            }
            if readAlong && !hasChosenNarration {
                let candidate = requestedNarration
                selectedEdition = deviceOnly || candidate == "device" ? nil : candidate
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
        .onChange(of: sleepMode) { syncAmbience() }
        .onChange(of: hasCatalogAccess) { _, allowed in
            if !allowed { stopGoodnightAudio(); stopAudio(); nowPlaying.disconnect(); bedtimeScreen = false }
        }
        .onChange(of: playbackSpeed) { applySpeedChange() }
        .onChange(of: phase) { _, new in
            if new != .active && !sleepMode && !readAlong { stopAudio(); save(); verified = nil }
        }
        .onChange(of: client.editionChange) {
            stopGoodnightAudio()
            if let edition = cachedPlaybackEdition, client.cachedPage(edition: edition, page: page + 1) == nil {
                if readAlong {
                    pauseAudio()
                    showFamilyNarrationRecovery()
                } else {
                    stopAudio()
                    audioError = "家庭旁白已停用，请改用设备朗读。"
                }
            }
        }
        .onChange(of: client.generation) {
            stopGoodnightAudio()
            stopAudio()
            nowPlaying.disconnect()
            sleepMode = bedtimeMinutes != nil
            familyNarrationBlocked = false
            revealBedtimeOnPlayback = false
            bedtimeScreen = false
            selectedEdition = nil
            narrations = []
            hasChosenNarration = false
            route = nil
            nextRoute = nil
            useOriginal = false
            voiceChosenHere = false
            savedAudio = nil
            position = 0
            audioDuration = nil
            speechIndex = 0
        }
    }

    private var requestedNarration: String? {
        let preferred = book.preferredNarration(profile: store.family?.profileID)
        if !readAlong { return initialEdition ?? preferred ?? visit?.narrationEdition }
        let resume = (visit?.page ?? 0) > 0 || (visit?.position ?? 0) > 0
        if !resume, initialEdition == nil {
            return book.automaticEdition(months: store.ageMonths, items: narrations, preferred: preferred)
        }
        return ReadAlongNarrationRecovery.requestedEdition(explicit: initialEdition,
            hasReadingPosition: resume, previous: visit?.narrationEdition, preferred: preferred)
    }

    private func autoplayOnce() async {
        guard autoplay, !didAutoplay else { return }
        didAutoplay = true
        for version in following { queue.add(version) }
        SproutFeedback.shared.stopPrompt()
        if readAlong, client.connected, !deviceOnly, initialEdition == nil,
           requestedNarration == nil, settings.preferFamily || settings.choices[book.narrationContext.key] == .family {
            await refreshNarrations()
            guard !Task.isCancelled, playback == nil, !voiceChosenHere else { return }
        }
        let candidate = requestedNarration
        hasChosenNarration = true
        if deviceOnly || candidate == "device" {
            selectedEdition = nil
        } else if let candidate {
            if readAlong {
                // Keep the requested edition even if discovery is offline. Only an explicit
                // fallback action may choose a different voice in this mode.
                selectedEdition = candidate
            } else {
                await refreshNarrations()
                selectedEdition = narrations.first { $0.editionId == candidate }?.editionId
            }
        }
        guard !Task.isCancelled else { return }
        if let bedtimeMinutes {
            sleepMinutes = bedtimeMinutes
            sleepDeadline = bedtimeMinutes > 0 ? .now.advanced(by: .seconds(bedtimeMinutes * 60)) : nil
        }
        // Autoplay must not attempt a known missing track or select speech for the family.
        if readAlong && needsDeviceConsent { return }
        startAudio()
        if !readAlong && selectedEdition == nil && initialEdition != nil && !deviceOnly {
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
        .task(id: readKey + book.versionID.uuidString + String(playbackID == nil)) {
            guard readAlong, scope == nil, phase == .active, !sleepMode,
                  playbackID == nil, hasCatalogAccess, let profile = store.family?.profileID else { return }
            let current = page
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, current == page, phase == .active, !sleepMode, playbackID == nil,
                  profile == store.family?.profileID, hasCatalogAccess, visit != nil else { return }
            saveStoryCoverage(profile: profile, start: 0, end: 1)
        }
        .task(id: narrationKey) { await refreshNarrations() }
        .task(id: cachedPlaybackEdition) { await monitorCachedPlayback() }
        .task(id: permissionEnd) { await stopAtExpiry() }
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

    private var storyReadingGuide: StoryReadingGuide? {
        guard scope == nil, let profile = store.family?.profileID else { return nil }
        return ReadAlongLocalPreferences(profile: profile).storyReadingGuide(for: book.versionID)
    }

    private var readerPage: some View {
        VStack(spacing: 14) {
            if readAlong && sleepMode {
                sleepCover
            } else if sleepMode {
                Label(book.title, systemImage: "moon.stars.fill").font(SproutTheme.heading)
            } else {
                StoryPageArtwork(profileID: scope == nil ? store.family?.profileID : nil, bookID: book.id,
                                 versionID: book.versionID, page: page, fallbackStyle: book.art)
                if readAlong { sentenceDisplay } else {
                    Text(book.pages[page]).font(.system(.title2, design: .serif))
                }
                if readAlong, let guide = storyReadingGuide {
                    let pageCue = guide.cue(for: page)
                    let pageRefrain = guide.trimmedRefrain
                    if pageCue != nil || pageRefrain != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            if let pageCue {
                                Label {
                                    Text(pageCue)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(readerTheme.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                } icon: {
                                    Image(systemName: "sparkles")
                                        .foregroundStyle(readerTheme.accent)
                                }
                            }
                            if let pageRefrain {
                                Text("🌟 互动口号 · \(pageRefrain)")
                                    .font(.caption.bold())
                                    .foregroundStyle(SproutTheme.hex(0x28251C))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(readerTheme.homeAction.opacity(0.92), in: Capsule())
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(readerTheme.cream.opacity(sleepMode ? 0.16 : 0.65), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(readerTheme.outline)
                        )
                        .accessibilityElement(children: .combine)
                    }
                }
                if (store.ageMonths ?? book.minAgeMonths) < 24 {
                    Text("家长可以放下屏幕，抱着宝宝轻声讲这一页。").font(.callout).foregroundStyle(.secondary)
                }
            }
            if readAlong && canNarrate {
                playerPanel
            } else {
                Text("第 \(page + 1) 页，共 \(book.pages.count) 页").font(.subheadline).foregroundStyle(.secondary)
                if canNarrate { learningNarrationControls }
                pageControls
            }
            if let message = store.message { Text(message).foregroundStyle(.red) }
        }
        .padding()
        .foregroundStyle(readAlong ? readerTheme.ink : Color.primary)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    private var sleepCover: some View {
        VStack(spacing: 10) {
            ReadAlongCover(book: book, profile: scope == nil ? store.family?.profileID : nil, ratio: 1.85)
                .frame(maxWidth: 282)
                .clipShape(RoundedRectangle(cornerRadius: 23))
                .overlay { RoundedRectangle(cornerRadius: 23).strokeBorder(readerTheme.outline) }
                .overlay(alignment: .bottomTrailing) {
                    SproutMascot(pose: .sleep, size: 62).offset(x: 12, y: 9)
                }
                .padding(.horizontal, 12)
            Text(book.title).font(.system(.title2, design: .rounded, weight: .bold))
                .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
        }
    }

    private var pageControls: some View {
        pageLayout {
            Button("上一页", systemImage: "arrow.left") { movePage(by: -1) }
                .buttonStyle(SproutButtonStyle(color: .sky, wide: true))
                .disabled(page == 0)
            if page + 1 == book.pages.count {
                Button("完成共读", systemImage: "star.fill", action: finishReading)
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
                    .background((pageHighlight || highlightedSentence == index) ? readerTheme.star.opacity(0.38) : .clear,
                                in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }

    private var needsDeviceConsent: Bool {
        selectedEdition == nil && temporaryBuiltIn != book.versionID &&
            (approvedPageUnavailable || !systemAudio.available)
    }

    private var mainAction: ReadAlongTransportAction {
        .resolve(active: playback != nil, preparing: preparingAudio, blocked: blockedEditionReason != nil,
                 retryable: familyNarrationBlocked, needsDeviceConsent: needsDeviceConsent)
    }

    private var playerPanel: some View {
        VStack(spacing: 12) {
            pageMeter
            transport
            if preparingAudio { ProgressView("正在准备旁白") }
            if let reason = blockedEditionReason ?? audioError {
                Text(reason).font(.footnote).foregroundStyle(readerTheme.secondary)
            }
            if familyNarrationBlocked && blockedEditionReason == nil {
                Button(hasApprovedCurrentPage ? "改用普通旁白继续" : "改用临时设备朗读继续",
                       systemImage: "speaker.wave.2", action: confirmDeviceNarration)
                    .frame(minHeight: 44)
            }
            voicePanel
            if let offlineNote { Text(offlineNote).font(.footnote).foregroundStyle(readerTheme.secondary) }
            playerTools
            modeControls
        }
        .onChange(of: sleepMinutes) {
            sleepDeadline = sleepMinutes > 0 ? .now.advanced(by: .seconds(sleepMinutes * 60)) : nil
            familyAudio.cancelFade()
        }
    }

    private var pageMeter: some View {
        VStack(spacing: 4) {
            HStack {
                Menu {
                    ForEach(book.pages.indices, id: \.self) { index in
                        Button("第 \(index + 1) 页") { seek(to: index) }
                    }
                } label: {
                    Label("第 \(page + 1) / \(book.pages.count) 页", systemImage: "list.number")
                        .frame(minHeight: 44)
                }.accessibilityHint("跳到指定页")
                Spacer(minLength: 5)
                rateMenu
            }.font(.subheadline.weight(.semibold)).foregroundStyle(readerTheme.secondary)
            if let remainingText {
                Text(remainingText).font(SproutTheme.meta).monospacedDigit().foregroundStyle(readerTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            ProgressView(value: Double(page + 1), total: Double(max(1, book.pages.count)))
                .tint(readerTheme.accent).accessibilityHidden(true)
        }
    }

    private var rateMenu: some View {
        Menu {
            ForEach(ReadAlongPlaybackRate.allCases, id: \.rawValue) { rate in
                Button {
                    storedRate = rate.rawValue
                } label: {
                    if playbackSpeed == rate.rawValue {
                        Label(rate.display, systemImage: "checkmark")
                    } else {
                        Text(rate.display)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "speedometer")
                Text(ReadAlongPlaybackRate(rawValue: playbackSpeed)?.display ?? "1.0×").monospacedDigit()
                Image(systemName: "chevron.down").font(.caption.bold())
            }
            .padding(.horizontal, 12).frame(minHeight: 44)
            .foregroundStyle(readerTheme.accent)
            .background(readerTheme.secondarySurface, in: Capsule())
        }
        .accessibilityLabel("调整语速")
        .accessibilityValue(ReadAlongPlaybackRate(rawValue: playbackSpeed)?.display ?? "1.0×")
        .accessibilityIdentifier("readAlong.playbackRate")
    }

    private var transport: some View {
        VStack(spacing: 10) {
            if typeSize >= .xxLarge { primaryControl }
            HStack(spacing: 12) {
                pageButton(forward: false)
                if typeSize < .xxLarge { primaryControl }
                else { Spacer() }
                pageButton(forward: true)
            }
        }.padding(.vertical, 4)
    }

    private func pageButton(forward: Bool) -> some View {
        let finish = forward && page + 1 == book.pages.count
        let symbol = finish ? "checkmark" : (forward ? "forward.end.fill" : "backward.end.fill")
        let name = finish ? "完成共读" : (forward ? "下一页" : "上一页")
        return Button {
            if finish { finishReading() }
            else { movePage(by: forward ? 1 : -1) }
        } label: {
            Image(systemName: symbol).font(.title3.bold()).frame(width: 52, height: 52)
                .background(readerTheme.secondarySurface, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .disabled((!forward && page == 0) || (finish && visit == nil))
    }

    private func finishReading() {
        stopAudio()
        save(finish: true)
        if visit?.finishedAt != nil {
            if let pendingStar, !sleepMode {
                starSheet = pendingStar
                self.pendingStar = nil
            } else { dismiss() }
        }
    }

    private var primaryControl: some View {
        let action = mainAction
        let title: String
        let symbol: String
        switch action {
        case .cancel: (title, symbol) = ("取消准备", "xmark")
        case .pause: (title, symbol) = ("暂停", "pause.fill")
        case .retry: (title, symbol) = ("重试旁白", "arrow.clockwise")
        case .temporary: (title, symbol) = ("临时朗读", "play.fill")
        case .chooseAlternative:
            (title, symbol) = (hasApprovedCurrentPage ? "换普通旁白" : "临时朗读", "speaker.wave.2.fill")
        case .play: (title, symbol) = (position > 0 ? "继续听" : "播放", "play.fill")
        }
        return Button {
            switch action {
            case .cancel, .pause: pauseAudio()
            case .chooseAlternative: confirmDeviceNarration()
            case .temporary:
                temporaryBuiltIn = book.versionID
                startAudio()
            case .retry, .play: startAudio()
            }
        } label: {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(ReadAlongJelly(tone: .honey))
        .accessibilityIdentifier("readAlong.transport")
    }

    private func lockVoice(_ resolution: NarrationResolution) {
        route = resolution
        if resolution.notice != nil {
            Self.narrationLog.notice("voice_fallback target=\(resolution.target.key, privacy: .public)")
        }
    }

    private func remember(_ role: NarratorRole?) {
        var updated = settings
        updated.choices[book.narrationContext.key] = role
        updated.save(owner: client.narrationCacheScope)
        voiceChosenHere = true
    }

    private func chooseSystem(_ role: NarratorRole?, edition: ReadAlongApprovedAudio.BookDefault? = nil) {
        remember(role)
        var updated = settings
        updated.pickTrack(edition?.voice, version: book.versionID)
        updated.save(owner: client.narrationCacheScope)
        #if DEBUG
        if ProductScope.current.localPreview { PreviewVoicesStore.shared.select(nil, for: book.versionID) }
        #endif
        var choice = book.routedVoice(months: store.ageMonths, manual: role)
        if let edition {
            let audio = ListeningAudio(approved: book.approvedNarration, pages: book.pages,
                                       usePreview: false, bookDefault: edition)
            choice = NarrationResolution(target: choice.target, original: audio)
        }
        if let notice = choice.notice, playback != nil || position > 0 {
            narrationDownloadMessage = notice
        }
        if (playback != nil || position > 0) && !familyNarrationBlocked && blockedEditionReason == nil && !needsDeviceConsent {
            nextRoute = choice
        } else {
            applySystem(choice)
        }
    }

    private func applySystem(_ choice: NarrationResolution) {
        nextRoute = nil
        lockVoice(choice)
        useOriginal = false
        selectedEdition = nil
        cachedPlaybackEdition = nil
        temporaryBuiltIn = nil
        temporaryNarration = false
        approvedPageUnavailable = false
        familyNarrationBlocked = false
        audioError = nil
        narrationDownloadMessage = nil
        savedAudio = nil
        fullTimings = nil
    }

    private var voicePanel: some View {
        VStack(spacing: 4) {
            if book.isOriginalReadAlong || !narrations.isEmpty || selectedEdition != nil {
                Menu {
                    if book.isOriginalReadAlong {
                        ForEach(ReadAlongApprovedAudio.BookDefault.editions(version: book.versionID,
                                                                          months: store.ageMonths), id: \.name) { edition in
                            Button(edition.label) { chooseSystem(nil, edition: edition) }
                        }
                        ForEach(settings.options(book.narrationContext, months: store.ageMonths,
                                                 hasFamily: false), id: \.self) { role in
                            Button(role.title) { chooseSystem(role) }
                        }
                        if ReadAlongBook.title(book.versionID)?.reader != nil {
                            Button("绘本原声") {
                                stopAudio()
                                applySystem(book.routedVoice(months: store.ageMonths))
                                useOriginal = true
                                voiceChosenHere = true
                                position = 0
                            }
                        }
                    } else {
                        Button(deviceOptionTitle) { switchNarration(nil) }
                    }
                    ForEach(narrations) { item in
                        Button(item.label) {
                            remember(.family)
                            nextRoute = nil
                            switchNarration(item.editionId)
                        }
                    }
                } label: {
                    HStack {
                        voiceLabel
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityHint("切换这本书的旁白")
            } else { voiceLabel }
            if let nextRoute {
                Text((page + 1 < book.pages.count ? "下一页换成" : "下次播放使用") + nextRoute.audio.title)
                    .font(.footnote)
            }
            if selectedEdition == nil { defaultNarrationStatus }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .modifier(SproutCard(radius: 20))
    }

    private var voiceLabel: some View {
        Label(activeNarrationTitle, systemImage: "waveform")
            .font(.subheadline.bold())
            .fixedSize(horizontal: false, vertical: true)
    }

    private var playerTools: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if sleepMode || sleepDeadline != nil {
                Menu {
                    Picker("睡眠定时", selection: $sleepMinutes) {
                        Text("不定时").tag(0)
                        ForEach([15, 30, 45], id: \.self) { Text("\($0) 分钟").tag($0) }
                    }.pickerStyle(.inline)
                } label: {
                    toolLabel(sleepMinutes == 0 ? "定时" : "\(sleepMinutes) 分", icon: "timer")
                }.accessibilityValue(sleepMinutes == 0 ? "未设置" : "\(sleepMinutes) 分钟")
            }
            Button(action: changeMode) {
                toolLabel(sleepMode ? "看图" : "睡前", icon: sleepMode ? "book.fill" : "moon.stars.fill")
            }
            Menu {
                if !sleepMode { Toggle("播完自动翻页", isOn: $autoFlip) }
                Button("重听本页", systemImage: "gobackward", action: replayPage)
                    .disabled(needsDeviceConsent || blockedEditionReason != nil)
                if scope == nil && bedtimeMinutes != 0 { queueMenu }
                if sleepMode && playback != nil {
                    Button("熄屏伴读", systemImage: "moon.fill") { bedtimeScreen = true }
                }
            } label: {
                toolLabel("更多", icon: "ellipsis.circle")
            }
            AirPlayRouteControl(tint: readerTheme.accent)
                .frame(width: 46, height: 46).background(readerTheme.card, in: Circle())
                .accessibilityLabel("AirPlay")
        }
        .buttonStyle(.plain)
    }

    private func toolLabel(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.subheadline.bold())
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(readerTheme.card, in: RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
    }

    private var queueMenu: some View {
        Menu("播放列表（\(queue.editions.count)）", systemImage: "text.line.first.and.arrowtriangle.forward") {
            let candidates = store.playableReadAlongBooks(signedIn: client.fullCatalogAccess).filter {
                $0.versionID != book.versionID && ($0.shelvedAt != nil || ReadAlongBook.title($0.versionID) != nil)
            }
            ForEach(candidates, id: \.versionID) { item in
                Button("接下来播放 · \(item.title)") { queue.add(item.versionID) }
                    .disabled(queue.editions.contains(item.versionID))
            }
        }
    }

    private func changeMode() {
        // Looking at pictures must not cancel a sleep timer or restart the audio.
        sleepMode.toggle()
        revealBedtimeOnPlayback = sleepMode && preparingAudio
        bedtimeScreen = sleepMode && playback != nil && !preparingAudio
    }

    @ViewBuilder private var modeControls: some View {
        if scope == nil && !sleepMode {
            NavigationLink {
                ReadAlongCoReading(store: store, book: book, startingPage: page)
            } label: {
                Label("亲子共读", systemImage: "heart.fill").frame(minHeight: 44)
            }.simultaneousGesture(TapGesture().onEnded { pauseAudio() })
        }
        if bedtimeMinutes != nil {
            Button("结束睡前播放", systemImage: "xmark.circle") {
                stopAudio()
                nowPlaying.disconnect()
                sleepDeadline = nil
                ritualFinished = true
            }.font(.subheadline).foregroundStyle(readerTheme.secondary).frame(minHeight: 44)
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

    private func playClosing(edition: String?) async {
        guard sleepMode, readAlong, scope == nil, let profile = store.family?.profileID,
              !Task.isCancelled, !sleepPlayback.interrupted else { return }
        let preferences = ReadAlongLocalPreferences(profile: profile)
        let clip: Data?
        switch preferences.closingVoice {
        case "local":
            guard preferences.permitsLocalEnding(for: nil) else { return }
            clip = try? Data(contentsOf: preferences.goodnightFile)
        case "family":
            guard let edition, !ProductScope.current.localPreview else { return }
            clip = try? await client.goodnight(edition: edition, page: page + 1)
        default: return
        }
        guard let clip, profile == store.family?.profileID, !Task.isCancelled, !sleepPlayback.interrupted else { return }
        try? await goodnightAudio.playClip(clip)
    }

    private func stopGoodnightAudio() {
        goodnightAudio.stop()
    }

    private func syncAmbience() {
        ambience?.stop()
        ambience = nil
        guard readAlong, scope == nil, !sleepMode, playbackID != nil, let profile = store.family?.profileID,
              ReadAlongLocalPreferences(profile: profile).ambience,
              let file = ReadAlongBook.media("Cottage/breeze.wav"),
              let breeze = try? AVAudioPlayer(contentsOf: file) else { return }
        breeze.volume = 0.12
        breeze.numberOfLoops = -1
        breeze.play()
        ambience = breeze
    }

    private var bedtimeDisplay: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 10) {
                Text(book.title).font(.title3.weight(.medium))
                Text(activeNarrationTitle).font(SproutTheme.meta)
                if let remainingText { Text(remainingText).font(.footnote.monospacedDigit()) }
                Text("点按屏幕显示播放控制").font(.footnote)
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
            goodnightAudio.fadeOut(over: max(0, Double(remaining.seconds)))
            ambience?.setVolume(0, fadeDuration: max(0, Double(remaining.seconds)))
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

    private var learningNarrationControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !narrations.isEmpty { familyNarrationPicker }
            if !sleepMode { Toggle("播完自动翻页", isOn: $autoFlip) }
            if quietBedtime {
                Button(sleepMode ? "看图共读" : "睡前纯音频",
                       systemImage: sleepMode ? "book" : "moon.stars") {
                    sleepMode.toggle()
                    bedtimeScreen = sleepMode && playback != nil && !preparingAudio
                }.frame(minHeight: 44)
            }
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
            Button(playback == nil ? playbackActionTitle : preparingAudio ? "取消准备" : "暂停",
                   systemImage: playback == nil ? "play.fill" : preparingAudio ? "xmark" : "pause.fill") {
                if playback == nil { startAudio() }
                else { pauseAudio() }
            }
            .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
            if !readAlong && narrations.contains(where: { $0.editionId == selectedEdition && $0.isFixture }) {
                Text("家庭服务测试音效").font(.caption).foregroundStyle(.secondary)
            }
            if preparingAudio { ProgressView("正在准备旁白") }
            if let reason = blockedEditionReason ?? audioError { SproutMessage(text: reason) }
            if familyNarrationBlocked || blockedEditionReason != nil {
                Button(hasApprovedCurrentPage ? "改用普通旁白继续" : "改用临时设备朗读继续",
                       systemImage: "speaker.wave.2", action: confirmDeviceNarration)
                    .frame(minHeight: 44)
            }
        }
    }

    private var blockedEditionReason: String? {
        guard readAlong, let selectedEdition else { return nil }
        switch client.availability(selectedEdition, for: book.versionID) {
        case .unavailable: return "原家庭旁白已停用，进度已保留。可换旁白，或请家长重新录制。"
        case .making: return "家庭旁白正在制作。可以先选其他旁白。"
        case .download, .check: return nil
        }
    }

    private var playbackActionTitle: String {
        if familyNarrationBlocked { return "重试家庭旁白" }
        return sleepMode ? "开始睡前播放" : "播放旁白"
    }

    private var activeNarrationTitle: String {
        if familyNarrationBlocked || blockedEditionReason != nil { return "家庭旁白暂不可用" }
        if let edition = selectedEdition, let narration = narrations.first(where: { $0.editionId == edition }) {
            return narration.isFixture ? "家庭服务测试音效" : "家庭旁白 · " + narration.label
        }
        if selectedEdition != nil { return "正在检查家庭旁白" }
        #if DEBUG
        if ProductScope.current.localPreview && (temporaryNarration || needsDeviceConsent || temporaryBuiltIn == book.versionID) {
            let role = PreviewVoicesStore.shared.role(for: book.versionID)
            return role.map { $0.label + "示例 · 临时设备朗读" } ?? "体验模式 · 临时设备朗读"
        }
        #endif
        if temporaryNarration { return ReadAlongApprovedAudio.fallbackTitle }
        return deviceOptionTitle
    }

    private var hasApprovedCurrentPage: Bool {
        systemAudio.available &&
            systemAudio.track(page: page) != nil
    }

    private var familyNarrationPicker: some View {
        // A bound method here can crash Swift 6.2 IR generation for x86_64 simulators.
        let selection = Binding<String?>(
            get: { selectedEdition },
            set: { next in switchNarration(next) }
        )
        return Picker(readAlong ? "全部声音" : "绘本旁白", selection: selection) {
            Text(readAlong ? deviceOptionTitle : "设备朗读").tag(nil as String?)
            if let selectedEdition, !narrations.contains(where: { $0.editionId == selectedEdition }) {
                Text("原家庭旁白").tag(Optional(selectedEdition))
            }
            ForEach(narrations) { item in Text(item.label).tag(Optional(item.editionId)) }
        }
    }

    private var deviceOptionTitle: String {
        if !approvedPageUnavailable && systemAudio.available {
            return systemAudio.title
        }
        return temporaryBuiltIn != book.versionID
            ? ReadAlongApprovedAudio.missingTitle : ReadAlongApprovedAudio.fallbackTitle
    }

    private func switchNarration(_ next: String?) {
        guard selectedEdition != next else { return }
        let playing = playback != nil
        let sentence = highlightedSentence ?? resumeSentence
        let hadFamilyFailure = familyNarrationBlocked
        stopAudio()
        hasChosenNarration = true
        familyNarrationBlocked = false
        if hadFamilyFailure { audioError = nil }
        offlineNote = nil
        permissionEnd = nil
        fullTimings = nil
        selectedEdition = next
        resumeSentence = sentence
        position = 0
        audioDuration = nil
        speechIndex = 0
        savedAudio = nil
        if playing && !(readAlong && needsDeviceConsent) { startAudio() }
        else { updateLockScreen(force: true) }
    }

    private func applySentenceResume(starts: [Double]) {
        guard let sentence = resumeSentence else { return }
        position = ReadAlongTimeline.restart(at: sentence, starts: starts)
        if starts.indices.contains(sentence) { resumeSentence = nil }
    }

    @ViewBuilder private var defaultNarrationStatus: some View {
        if !useOriginal, let notice = route?.notice, !temporaryNarration {
            Text(notice).font(.footnote)
            if !ProductScope.current.localPreview && !needsDeviceConsent && temporaryBuiltIn != book.versionID {
                Button("下载所选旁白", action: redownloadNarration).disabled(narrationDownload != nil)
            }
        }
        if needsDeviceConsent || temporaryBuiltIn == book.versionID || temporaryNarration {
            if needsDeviceConsent {
                Text("临时朗读使用本机声音，音质较差。")
                    .font(.footnote).foregroundStyle(readerTheme.secondary)
            }
            if directSpeechBook == book.versionID {
                Text("设备无法缓存这本书，正在使用同一音色直接朗读。").font(.footnote)
            } else if ProductScope.current.localPreview {
                Text(needsDeviceConsent ? "选择临时朗读后才使用本机音色。" : "当前使用本机音色。").font(.footnote)
            } else if narrationDownload != nil {
                ProgressView("正在下载旁白音频")
            } else {
                Button("重新下载旁白音频", systemImage: "arrow.down.circle.fill", action: redownloadNarration)
                    .font(.subheadline.bold()).frame(minHeight: 44)
            }
        }
        if let narrationDownloadMessage { Text(narrationDownloadMessage).font(.footnote) }
    }

    private func redownloadNarration() {
        guard narrationDownload == nil else { return }
        var asset = book.approvedNarration
        let target = route?.target
        if asset.isBundled && !useOriginal { asset.variant = target }
        let revision = asset.version
        narrationDownloadMessage = nil
        narrationDownload = Task {
            defer { narrationDownload = nil }
            do {
                if let variant = asset.variant {
                    for candidate in variant.candidates {
                        try Task.checkCancellation()
                        asset.variant = candidate
                        if ReadAlongApprovedAudio.hasEdition(asset) { break }
                        do {
                            try await ReadAlongApprovedAudio.download(asset)
                            break
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            Self.narrationLog.notice("voice_download_failed role=\(candidate.key, privacy: .public)")
                            if candidate == variant.candidates.last { throw error }
                        }
                    }
                } else {
                    try await ReadAlongApprovedAudio.download(asset)
                }
                guard revision == book.versionID, target == route?.target, selectedEdition == nil else { return }
                let choice = book.routedVoice(months: store.ageMonths, manual: target?.role)
                if playback != nil || position > 0 {
                    nextRoute = choice
                    return
                }
                lockVoice(choice)
                approvedPageUnavailable = false
                temporaryBuiltIn = nil
                narrationDownloadMessage = "旁白已下载。"
            } catch is CancellationError {} catch {
                if revision == book.versionID { narrationDownloadMessage = error.localizedDescription }
            }
        }
    }

    private func applySpeedChange() {
        // File players can change rate in place. A submitted speech utterance cannot.
        if playback != nil && deviceAudio.isSpeaking && !sleepPlayback.interrupted {
            stopAudio(pause: true, keepSession: true)
            startAudio()
            revealBedtimeOnPlayback = false
        } else {
            configurePlaybackSpeed()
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
            if readAlong && !voiceChosenHere && !deviceOnly && playback == nil && position == 0 && !didAutoplay {
                let candidate = requestedNarration
                selectedEdition = candidate == "device" ? nil : candidate
            }
            if !hasChosenNarration && playback == nil {
                let preferred = requestedNarration
                if deviceOnly || preferred == "device" {
                    selectedEdition = nil
                } else if readAlong {
                    selectedEdition = preferred
                } else {
                    selectedEdition = items.first(where: { $0.editionId == preferred })?.editionId
                }
                if let savedAudio, savedAudio.edition == selectedEdition, savedAudio.page == page {
                    position = savedAudio.position
                    self.savedAudio = nil
                }
                hasChosenNarration = true
            }
            if !readAlong, let savedAudio, !items.contains(where: { $0.editionId == savedAudio.edition }) {
                self.savedAudio = nil
            }
            if let selectedEdition, !items.contains(where: { $0.editionId == selectedEdition }) {
                if readAlong {
                    pauseAudio()
                    showFamilyNarrationRecovery()
                } else {
                    stopAudio()
                    self.selectedEdition = nil
                    audioError = "家庭旁白已停用，可以改用设备朗读。"
                    position = 0
                    audioDuration = nil
                    speechIndex = 0
                    updateLockScreen(force: true)
                }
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
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        if seconds > 0, scope == nil, let visit, visit.finishedAt == nil, visit.versionID == book.versionID {
            visit.listeningSeconds = (visit.listeningSeconds ?? 0) + seconds
            visit.lastHeardAt = .now
            visit.heardEdition = selectedEdition ?? "device"
        }
        return listeningBudget.allowed(seconds: seconds)
    }

    private func startAudio() {
        SproutFeedback.shared.stopPrompt()
        configurePlaybackSpeed()
        if readAlong && !listeningBudget.allowed() {
            audioError = "今天的收听时间已用完。家长可在收听设置中调整。"
            return
        }
        if blockedEditionReason != nil { showFamilyNarrationRecovery(); return }
        guard hasCatalogAccess, !ritualFinished, playback == nil, canNarrate, book.pages.indices.contains(page),
              phase == .active || sleepMode, scope == nil || scope == client.libraryScope,
              canRead || sleepMode, sleepPlayback.start() else { return }
        let id = UUID()
        let requestedEdition = selectedEdition
        if let savedAudio, savedAudio.edition == requestedEdition, savedAudio.page == page {
            position = savedAudio.position
            self.savedAudio = nil
        } else if requestedEdition == nil {
            savedAudio = nil
        }
        let bedtime = sleepMode
        revealBedtimeOnPlayback = bedtime
        familyNarrationBlocked = false
        preparingAudio = true
        let background = bedtime || readAlong
        goodnightAudio.fadeDeadline = nil
        if sleepDeadline == nil { familyAudio.fadeDeadline = nil }
        playbackID = id
        audioError = nil
        narrationDownloadMessage = nil
        if background && !nowPlaying.isConnected { connectLockScreen() }
        playback = Task {
            defer {
                if playbackID == id {
                    ambience?.stop()
                    recordListening(ending: true)
                    playback = nil
                    playbackID = nil
                    cachedPlaybackEdition = nil
                    preparingAudio = false
                    sleepPlayback.stop()
                    updateLockScreen(force: true)
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio)
                try session.setActive(true)
                var edition: String? = nil
                if let requestedEdition {
                    do {
                        edition = try await prepareFamilyNarration(requestedEdition, for: narrationBook)
                        savedAudio = nil
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        if readAlong {
                            guard playbackID == id, !Task.isCancelled else { return }
                            showFamilyNarrationRecovery()
                            return
                        }
                        useDeviceNarration()
                    }
                }
                prepareTimings(edition)
                try Task.checkCancellation()
                syncAmbience()
                repeat {
                    try Task.checkCancellation()
                    if let scope {
                        let remote = try await OnlineBook.fetch(id: book.id, versionID: book.versionID, scope: scope)
                        guard remote.pages.map(\.text) == book.pages else { throw LibraryError.invalidBook }
                    }
                    // Count preparation time towards the lead. A cancelled seek must never start stale audio.
                    if let deadline = pageAudioDeadline, !sleepMode, phase == .active,
                       deadline > ContinuousClock.now {
                        try await ContinuousClock().sleep(until: deadline)
                    }
                    try Task.checkCancellation()
                    guard playbackID == id else { return }
                    pageAudioDeadline = nil
                    let playingPage = page
                    coverageStart = nil
                    if let currentEdition = edition {
                        do {
                            try await playFamilyEdition(currentEdition, playingPage: playingPage, playbackID: id)
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            if readAlong {
                                guard playbackID == id, !Task.isCancelled else { return }
                                showFamilyNarrationRecovery()
                                return
                            }
                            useDeviceNarration()
                            edition = nil
                        }
                    }
                    if edition == nil {
                        try await playDevice(playingPage: playingPage, playbackID: id)
                    }
                    try Task.checkCancellation()
                    guard playbackID == id, page == playingPage else { return }
                    let playedFromStart = coverageStart.map { $0 <= 0.001 } ?? false
                    saveAudioCoverage(completed: true)
                    let hasTime = recordListening(ending: true)
                    try Task.checkCancellation()
                    if !hasTime {
                        audioError = "今天的收听时间已用完。家长可在收听设置中调整。"
                        return
                    }
                    switch sleepPlayback.pageEnd(completed: playingPage, current: page, pageCount: book.pages.count,
                                                 advances: sleepMode || autoFlip || !queue.editions.isEmpty || (readAlong && playingPage == book.pages.count - 1)) {
                    case .ignore:
                        return
                    case .stop:
                        position = 0
                        speechIndex = 0
                        return
                    case .finish:
                        if readAlong, scope == nil { visit?.audioFinished = true }
                        position = 0
                        speechIndex = 0
                        save(finish: true)
                        if readAlong, scope == nil, let next = queue.next(),
                           let item = store.playableReadAlongBooks(signedIn: client.fullCatalogAccess).first(where: { $0.versionID == next }) {
                            pendingStar = nil
                            queuedBook = item
                            lockVoice(item.routedVoice(months: store.ageMonths))
                            useOriginal = false
                            temporaryBuiltIn = nil
                            nextRoute = nil
                            pageHighlight = false
                            voiceChosenHere = false
                            edition = nil
                            selectedEdition = nil
                            narrations = []
                            hasChosenNarration = true
                            temporaryNarration = false
                            approvedPageUnavailable = false
                            resumeSentence = nil
                            cachedPlaybackEdition = nil
                            page = 0
                            schedulePageLead()
                            highlightedSentence = nil
                            audioDuration = nil
                            visit = store.open(item)
                            if background { connectLockScreen(); updateLockScreen(force: true) }
                            if client.connected && !deviceOnly {
                                narrations = (try? await client.narrations(for: item.readAlongVoiceBook)) ?? []
                                try Task.checkCancellation()
                            }
                            let preferred = item.preferredNarration(profile: store.family?.profileID)
                            if !deviceOnly, let preference = item.automaticEdition(months: store.ageMonths, items: narrations, preferred: preferred),
                               preference != "device" {
                                selectedEdition = preference
                                do {
                                    edition = try await prepareFamilyNarration(preference, for: item.readAlongVoiceBook)
                                } catch is CancellationError { throw CancellationError() }
                                catch {
                                    guard playbackID == id, !Task.isCancelled else { return }
                                    showFamilyNarrationRecovery()
                                    return
                                }
                            }
                            prepareTimings(edition)
                            continue
                        }
                        ambience?.stop()
                        if background { nowPlaying.disconnect() }
                        if bedtimeMinutes != nil { ritualFinished = true }
                        await playClosing(edition: edition)
                        try Task.checkCancellation()
                        if !sleepMode && !ritualFinished { starSheet = pendingStar }
                        pendingStar = nil
                        sleepDeadline = nil
                        sleepMinutes = 0
                        return
                    case let .advance(next):
                        if readAlong, scope == nil, playedFromStart { visit?.heardWholePage = true }
                        turn(to: next)
                        if selectedEdition == nil { edition = nil }
                    }
                } while (phase == .active || background) && playbackID == id
            } catch is CancellationError {} catch {
                if playbackID == id && !Task.isCancelled {
                    audioError = error.localizedDescription
                    bedtimeScreen = false
                    revealBedtimeOnPlayback = false
                }
            }
        }
        updateLockScreen(force: true)
    }

    private func prepareTimings(_ edition: String?) {
        offlineNote = nil
        permissionEnd = nil
        fullTimings = readAlong && (edition != nil || temporaryBuiltIn != book.versionID)
            ? (edition == nil ? systemAudio.timings : ReadAlongDuration.pageDurations(book, edition: edition)) : nil
        if let edition, let local = client.offlineNarration(edition, book: narrationBook) {
            permissionEnd = local.expiry
            let stamp = local.expiry.formatted(.dateTime.month().day().hour().minute())
            if let fullTimings, let seconds = ReadAlongTimeline.remaining(
                durations: fullTimings, page: page, position: position, speed: playbackSpeed),
                local.expiry.timeIntervalSinceNow < Double(seconds) {
                offlineNote = "离线许可可能在本书播完前到期，请联网验证。有效至 " + stamp
            } else {
                offlineNote = "可离线听至 " + stamp
            }
        }
    }

    private func prepareFamilyNarration(_ edition: String, for book: VoiceBook) async throws -> String {
        let items: [FamilyVoiceClient.Narration]
        if narrations.contains(where: { $0.editionId == edition }) {
            items = narrations
        } else {
            items = try await client.narrations(for: book)
        }
        try Task.checkCancellation()
        guard let narration = items.first(where: { $0.editionId == edition }) else {
            throw VoiceFailure("所选家庭旁白暂不可用。")
        }
        try await client.prepareCachedEdition(narration, for: book)
        try Task.checkCancellation()
        narrations = items
        return narration.editionId
    }

    private func playDevice(playingPage: Int, playbackID id: UUID) async throws {
        let approved = readAlong && temporaryBuiltIn != book.versionID && systemAudio.available ? systemAudio.track(page: playingPage) : nil
        approvedPageUnavailable = readAlong && approved == nil
        if approvedPageUnavailable && temporaryBuiltIn != book.versionID {
            if ProductScope.current.localPreview { throw VoiceFailure("本页预制旁白不可用，请点「临时朗读」继续。") }
            throw VoiceFailure("这本书的预制旁白尚未下载。你可以重新下载，或主动选择临时设备朗读。")
        }
        let temporaryVoice = readAlong && approved == nil ? ReadAlongDeviceAudio.temporaryVoice(locale: book.language, version: book.versionID) : nil
        var track = approved
        if readAlong { temporaryNarration = approved == nil }
        if track == nil, !readAlong, let entry = ReadAlongBook.title(book.versionID),
           entry.pages.indices.contains(playingPage), let legacy = ReadAlongBook.media(entry.pages[playingPage].audio) {
            track = (legacy, entry.pages[playingPage].starts)
        }
        if track == nil, let profile = store.family?.profileID, scope == nil {
            track = ReadAlongDeviceAudio.track(book: book.id, revision: book.versionID, profile: profile, page: playingPage, voiceID: temporaryVoice)
        }
        if track == nil, sleepMode, scope == nil, temporaryBuiltIn == book.versionID,
           directSpeechBook != book.versionID, let profile = store.family?.profileID {
            // Some iOS voices speak normally but write zero frames when asked for a file.
            do {
                let renderer = ReadAlongDeviceAudio()
                try await renderer.prepare(book: book.id, revision: book.versionID, profile: profile,
                                           locale: book.language, pages: book.pages, voiceID: temporaryVoice, pageOnly: playingPage)
                track = ReadAlongDeviceAudio.track(book: book.id, revision: book.versionID, profile: profile,
                                                   page: playingPage, voiceID: temporaryVoice)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
            }
            try Task.checkCancellation()
            guard playbackID == id, page == playingPage else { throw CancellationError() }
            if track == nil { directSpeechBook = book.versionID }
        }

        if approved != nil && coverageFromSpeech && highlightedSentence != nil { resumeSentence = highlightedSentence }
        if let (url, starts) = track {
            pageHighlight = starts.isEmpty
            if pageHighlight {
                Self.narrationLog.info("timestamp_missing")
                resumeSentence = nil
            }
            applySentenceResume(starts: starts)
            if readAlong { listeningStarted = .now }
            try await familyAudio.playLocal(url: url, from: position) { duration in
                guard playbackID == id, page == playingPage else { return }
                audioDuration = duration
                coverageFromSpeech = false
                coverageStart = position < duration ? position / duration : 0
                showBedtimeIfReady()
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
        let rate = readAlong ? ReadAlongTemporarySpeech.liveRate(language: book.language, speed: playbackSpeed) : nil
        showBedtimeIfReady()
        try await deviceAudio.speak(text, language: book.language, fromSpeechIndex: speechIndex,
                                    voiceID: temporaryVoice, rate: rate) { offset in
            guard playbackID == id, page == playingPage else { return }
            speechIndex = offset
            let prefix = String(decoding: text.utf16.prefix(offset), as: UTF16.self)
            highlightedSentence = min(max(0, sentences.count - 1), prefix.filter { ".!?。！？".contains($0) }.count)
        }
    }

    private func stopAtExpiry() async {
        guard let end = permissionEnd else { return }
        do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
        catch { return }
        guard permissionEnd == end, !Task.isCancelled, cachedPlaybackEdition != nil else { return }
        pauseAudio()
        showFamilyNarrationRecovery()
        offlineNote = "离线许可已到期，请联网验证或选择其他旁白。"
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
            pauseAudio()
            if readAlong { showFamilyNarrationRecovery() }
            else { audioError = "家庭旁白无法继续验证，请改用设备朗读。" }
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
            showBedtimeIfReady()
            updateLockScreen(force: true)
        }
        let progress: (Double) -> Void = { seconds in
            guard playbackID == id, page == playingPage else { return }
            position = seconds
            highlightedSentence = ReadAlongTimeline.sentence(at: seconds, starts: familySentenceStarts)
            updateLockScreen()
        }
        pageHighlight = false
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
        saveStoryCoverage(profile: profile, start: start, end: end)
    }

    private func saveStoryCoverage(profile: UUID, start: Double, end: Double) {
        let preferences = ReadAlongLocalPreferences(profile: profile)
        var activity = preferences.activity
        let awarded = activity.record(book: book.id, revision: book.versionID, page: page,
                                      pageCount: book.pages.count, from: start, to: end,
                                      title: book.title, quiet: sleepMode)
        preferences.activity = activity
        if awarded && !sleepMode {
            pendingStar = ReadingReward(profile: profile, count: activity.starCount)
            SproutFeedback.shared.play(.star)
        }
    }

    private func showBedtimeIfReady() {
        preparingAudio = false
        guard sleepMode, revealBedtimeOnPlayback else { return }
        revealBedtimeOnPlayback = false
        withAnimation(.easeIn(duration: 0.6)) { bedtimeScreen = true }
    }

    private func showFamilyNarrationRecovery() {
        saveAudioCoverage()
        stopGoodnightAudio()
        bedtimeScreen = false
        revealBedtimeOnPlayback = false
        familyNarrationBlocked = true
        Self.narrationLog.notice("family_track_unavailable")
        audioError = ReadAlongNarrationRecovery.message(sentence: highlightedSentence ?? resumeSentence)
        save()
    }

    private func confirmDeviceNarration() {
        guard familyNarrationBlocked || blockedEditionReason != nil else { return }
        let sentence = ReadAlongNarrationRecovery.sentenceToResume(highlighted: highlightedSentence, pending: resumeSentence)
        if readAlong { temporaryBuiltIn = hasApprovedCurrentPage ? nil : book.versionID }
        switchNarration(nil)
        resumeSentence = sentence
        startAudio()
    }

    private func replayPage() {
        stopAudio(pause: true)
        savedAudio = nil
        resumeSentence = nil
        highlightedSentence = nil
        position = 0
        audioDuration = nil
        speechIndex = 0
        save()
        startAudio()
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
        ambience?.stop()
        stopGoodnightAudio()
        saveAudioCoverage()
        recordListening(ending: true)
        preparingAudio = false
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

    private func schedulePageLead() {
        guard !sleepMode, phase == .active else {
            pageAudioDeadline = nil
            return
        }
        let screen = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.screen
        let lead = ReadAlongTimeline.pageLead(framesPerSecond: screen?.maximumFramesPerSecond ?? 60)
        pageAudioDeadline = ContinuousClock.now.advanced(by: lead)
    }

    private func turn(to next: Int) {
        guard book.pages.indices.contains(next) else { return }
        save()
        verified = nil
        savedAudio = nil
        page = next
        schedulePageLead()
        pageHighlight = false
        if let nextRoute {
            applySystem(nextRoute)
            prepareTimings(nil)
        }
        approvedPageUnavailable = false
        if readAlong && !sleepMode && playback == nil { SproutFeedback.shared.play(.page) }
        highlightedSentence = nil
        resumeSentence = nil
        position = 0
        audioDuration = nil
        speechIndex = 0
        updateLockScreen(force: true)
        if let visit { store.checkpoint(visit, page: next, position: 0, elapsed: 0, narrationEdition: selectedEdition) }
    }

    private func connectLockScreen() {
        let cover: UIImage?
        if let url = ReadAlongBook.title(book.versionID)?.coverURL {
            cover = UIImage(contentsOfFile: url.path)
        } else if !readAlong, scope == nil, let profile = store.family?.profileID {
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
        nowPlaying.update(title: book.isOriginalReadAlong ? book.title : "家庭绘本", page: page, pageCount: book.pages.count, elapsed: position,
                          duration: audioDuration, playing: playback != nil && !preparingAudio && sleepPlayback.status == .playing,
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
    let tint: Color
    func makeUIView(context: Context) -> AVRoutePickerView {
        AVRoutePickerView()
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = UIColor(tint)
        uiView.activeTintColor = UIColor(tint)
    }
}
