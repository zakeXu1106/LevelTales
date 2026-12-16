import Combine
import AVFoundation
import SwiftUI

struct ReadAlongCoReading: View {
    @ObservedObject var store: LibraryStore
    let book: LibraryBook
    @ObservedObject private var client = FamilyVoiceClient.shared

    private var canShow: Bool {
        guard let owner = book.cloudOwner else { return true }
        return client.narrationCacheScope == owner && store.books.contains { $0.versionID == book.versionID }
    }
    @Environment(\.sproutTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var cursor: ReadAlongPromptCursor
    @State private var continueAtEnd = false
    @State private var example = false
    @State private var finished = false
    @State private var savedCount: Int?
    @State private var narrator = DevicePageNarrator()
    @State private var sample: Task<Void, Never>?
    @State private var excerpt: AVPlayer?
    @State private var problem: String?

    private let pages: [[String]]

    init(store: LibraryStore, book: LibraryBook, startingPage: Int = 0) {
        self.store = store
        self.book = book
        self.pages = book.pages.map { text in
            let split = ReadAlongTimeline.sentences(text)
            return split.isEmpty ? [text] : split
        }
        _cursor = State(initialValue: ReadAlongPromptCursor(page: min(startingPage, max(0, book.pages.count - 1))))
    }

    var body: some View {
        ScrollView {
            if !canShow { Text("请切回原家庭账号后重新打开。") }
            else if finished { summary }
            else if pages.indices.contains(cursor.page) { reader }
        }
        .foregroundStyle(theme.ink)
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("亲子共读")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onChange(of: scene) { _, phase in if phase != .active { stopExample() } }
        .onChange(of: canShow) { if !canShow { stopExample() } }
        .onChange(of: cursor) { stopExample() }
        .onChange(of: example) { if !example { stopExample() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { _ in stopExample() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)) { note in
                if note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ==
                    AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { stopExample() }
            }
        .onDisappear(perform: stopExample)
    }

    private var reader: some View {
        VStack(alignment: .leading, spacing: 16) {
            imageAndPrompt
            sentenceButtons
            pageButtons
            Toggle("点到最后一句后继续翻页", isOn: $continueAtEnd).frame(minHeight: 48)
            Toggle("轻声示范", isOn: $example).frame(minHeight: 48)
            if example {
                Button(book.listeningAudio.available ? "示范当前句" : "临时设备朗读本句", systemImage: "speaker.wave.1.fill", action: playExample)
                    .buttonStyle(ReadAlongJelly(compact: true))
            }
            if let problem { Text(problem).font(.subheadline) }
        }
        .padding(16)
        .frame(maxWidth: 660)
        .frame(maxWidth: .infinity)
    }

    private var imageAndPrompt: some View {
        VStack(alignment: .leading, spacing: 10) {
            StoryPageArtwork(profileID: store.family?.profileID, bookID: book.id,
                             versionID: book.versionID, page: cursor.page, fallbackStyle: book.art)
                .overlay(alignment: .trailing) {
                    if cursor.page + 1 < pages.count {
                        Button { movePage(1) } label: {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                                .containerRelativeFrame(.horizontal) { width, _ in width * 0.45 }
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("下一页")
                    }
                }
            Text("第 \(cursor.page + 1) 页，共 \(pages.count) 页").font(SproutTheme.meta)
            let sentences = pages[cursor.page]
            if cursor.sentence > 0 { Text(sentences[cursor.sentence - 1]).foregroundStyle(theme.secondary) }
            Text(sentences[cursor.sentence]).font(.system(size: 28, weight: .semibold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            if sentences.indices.contains(cursor.sentence + 1) {
                Text(sentences[cursor.sentence + 1]).foregroundStyle(theme.secondary)
            }
        }
    }

    private var sentenceButtons: some View {
        HStack(spacing: 12) {
            Button("上一句", systemImage: "chevron.left.circle.fill") { moveSentence(-1) }
                .disabled(cursor.sentence == 0 && (!continueAtEnd || cursor.page == 0))
            Spacer()
            Button("下一句", systemImage: "chevron.right.circle.fill") { moveSentence(1) }
                .disabled(cursor.sentence + 1 == pages[cursor.page].count && (!continueAtEnd || cursor.page + 1 == pages.count))
        }
        .font(.subheadline.weight(.semibold))
        .frame(minHeight: 48)
    }

    private var pageButtons: some View {
        HStack(spacing: 12) {
            Button { movePage(-1) } label: { Label("上一页", systemImage: "arrow.left").frame(maxWidth: .infinity) }
                .buttonStyle(ReadAlongJelly(compact: true)).disabled(cursor.page == 0)
            if cursor.page + 1 == pages.count {
                Button {
                    stopExample()
                    finished = true
                } label: { Label("共读完成", systemImage: "heart.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(ReadAlongJelly(compact: true))
            } else {
                Button { movePage(1) } label: { Label("下一页", systemImage: "arrow.right").frame(maxWidth: .infinity) }
                    .buttonStyle(ReadAlongJelly(compact: true))
            }
        }
    }

    private var summary: some View {
        VStack(spacing: 18) {
            SproutMessage(text: savedCount.map { "今天一起读了 \($0) 本。" } ?? "今天一起读完了一本。", pose: .holdBook)
            if savedCount == nil {
                Button("保存共读记录", systemImage: "checkmark.circle.fill", action: save)
                    .buttonStyle(ReadAlongJelly())
            }
            Button("返回", systemImage: "arrow.left.circle.fill") { dismiss() }.frame(minHeight: 48)
        }.padding(16)
    }

    private func movePage(_ amount: Int) { cursor.movePage(amount, pageCount: pages.count) }
    private func moveSentence(_ amount: Int) {
        cursor.moveSentence(amount, counts: pages.map(\.count), continueOnNextPage: continueAtEnd)
    }

    private func playExample() {
        stopExample()
        problem = nil
        let audio = book.listeningAudio
        if audio.available {
            guard let (url, starts) = audio.track(page: cursor.page),
                  let durations = audio.timings, durations.indices.contains(cursor.page),
                  let range = ReadAlongTimeline.sentenceRange(cursor.sentence, starts: starts, duration: durations[cursor.page])
            else { problem = "这句旁白暂时无法示范。"; return }
            let item = AVPlayerItem(url: url)
            item.forwardPlaybackEndTime = CMTime(seconds: range.upperBound, preferredTimescale: 600)
            let player = AVPlayer(playerItem: item)
            player.volume = 0.18
            player.seek(to: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
            excerpt = player
            player.play()
            return
        }
        let text = pages[cursor.page][cursor.sentence]
        sample = Task {
            do { try await narrator.speak(text, language: book.language, volume: 0.18) }
            catch is CancellationError {} catch { problem = "设备暂时没有适用的示范声音。" }
        }
    }

    private func stopExample() {
        excerpt?.pause()
        excerpt = nil
        sample?.cancel()
        sample = nil
        narrator.stop()
    }

    private func save() {
        guard let profile = store.family?.profileID else { return }
        let preferences = ReadAlongLocalPreferences(profile: profile)
        var log = preferences.coReading
        log.finish(book.id)
        preferences.coReading = log
        savedCount = log.counts.first?.books
    }
}

struct ReadAlongCoReadingHistory: View {
    let preferences: ReadAlongLocalPreferences

    var body: some View {
        List {
            let counts = preferences.coReading.counts
            if counts.isEmpty { Text("共读结束后保存的记录会显示在这里。") }
            ForEach(counts, id: \.day) { entry in
                LabeledContent(entry.day, value: "\(entry.books) 本")
            }
        }.navigationTitle("亲子共读记录")
    }
}
