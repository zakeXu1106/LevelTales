import SwiftUI
import AVFoundation

struct LibraryReaderView: View {
    @ObservedObject var store: LibraryStore
    let book: LibraryBook
    var scope: String? = nil
    var canNarrate = true
    @State private var familyNarration = false

    @ObservedObject private var client = FamilyVoiceClient.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var visit: ReadingVisit?
    @State private var page = 0
    @State private var position = 0.0
    @State private var started: ContinuousClock.Instant?
    @State private var verified: Int?
    @State private var problem: String?
    @State private var retry = 0

    private var canRead: Bool {
        book.pages.indices.contains(page) && phase == .active &&
            (scope == nil || (scope == client.libraryScope && verified == page))
    }

    var body: some View {
        ScrollView {
            if canRead {
                VStack(alignment: .leading, spacing: 20) {
                    LibraryIllustration(style: book.art, page: page)
                    Text("第 \(page + 1) 页，共 \(book.pages.count) 页")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(book.pages[page])
                        .font(.system(.title2, design: .serif))
                    if (store.ageMonths ?? book.minAgeMonths) < 24 {
                        Text("家长可以放下屏幕，抱着宝宝轻声讲这一页。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if canNarrate {
                        if client.edition(book.id, book.versionID) != nil {
                            Picker("选择旁白", selection: $familyNarration) {
                                Text("设备朗读").tag(false)
                                Text("家庭旁白").tag(true)
                            }.pickerStyle(.segmented)
                        }
                        if familyNarration {
                            FamilyPageAudio(bookID: book.id, versionID: book.versionID,
                                            pageNumber: page + 1, position: audioPosition(for: page))
                                .id(page)
                        } else {
                            DeviceNarrationView(text: book.pages[page], language: book.language)
                                .id(page)
                        }
                    }
                    HStack {
                        Button("上一页") { turn(to: page - 1) }
                            .disabled(page == 0)
                        Spacer()
                        if page + 1 == book.pages.count {
                            Button("完成共读") {
                                save(finish: true)
                                if visit?.finishedAt != nil { dismiss() }
                            }.disabled(visit == nil)
                        } else {
                            Button("下一页") { turn(to: page + 1) }
                        }
                    }.buttonStyle(.bordered)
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
            familyNarration = client.edition(book.id, book.versionID) != nil
            visit = store.open(book, scope: scope)
            page = min(max(visit?.page ?? 0, 0), max(0, book.pages.count - 1))
            position = visit?.position ?? 0
        }
        .onDisappear { save() }
        .onChange(of: phase) { _, new in
            if new != .active { save(); verified = nil }
        }
        .task(id: readKey) { await monitorAccessAndProgress() }
    }

    private var readKey: String {
        "\(page)|\(retry)|\(phase == .active)|\(client.generation)|\(client.libraryScope ?? "")"
    }

    /// Ignore position callbacks from a player dismantled during a rapid page turn.
    private func audioPosition(for expectedPage: Int) -> Binding<Double> {
        Binding(get: { page == expectedPage ? position : 0 }, set: { value in
            if page == expectedPage { position = value }
        })
    }

    private func turn(to next: Int) {
        guard book.pages.indices.contains(next) else { return }
        save()
        verified = nil
        page = next
        position = 0
        if let visit { store.checkpoint(visit, page: next, position: 0, elapsed: 0) }
    }

    @MainActor
    private func monitorAccessAndProgress() async {
        guard phase == .active else { return }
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
        store.checkpoint(visit, page: page, position: position, elapsed: elapsed, finish: finish)
    }
}

/// Uses only an installed, impersonal system voice for parent-child narration.
private struct DeviceNarrationView: View {
    let text: String
    let language: String
    @State private var speaker = AVSpeechSynthesizer()
    @State private var voice: AVSpeechSynthesisVoice?
    @State private var speaking = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if speaker.isPaused {
                    speaking = speaker.continueSpeaking()
                } else if speaker.isSpeaking {
                    if speaker.pauseSpeaking(at: .immediate) { speaking = false }
                } else if let voice {
                    let utterance = AVSpeechUtterance(string: text)
                    utterance.voice = voice
                    utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
                    speaker.usesApplicationAudioSession = false
                    speaker.speak(utterance)
                    speaking = true
                }
            } label: {
                Label(speaking ? "暂停设备朗读" : "设备朗读本页", systemImage: speaking ? "pause.circle" : "play.circle")
            }
            .disabled(voice == nil || phase != .active)
            if voice == nil {
                Text("设备上暂时没有本书语言的朗读声音。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .task {
            voice = AVSpeechSynthesisVoice.speechVoices().first {
                $0.language.caseInsensitiveCompare(language) == .orderedSame && !$0.voiceTraits.contains(.isPersonalVoice)
            }
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(250))
                    speaking = speaker.isSpeaking && !speaker.isPaused
                }
            } catch { }
        }
        .onChange(of: phase) { _, next in if next != .active { stop() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in stop() }
        .onDisappear { stop() }
    }

    private func stop() {
        speaker.stopSpeaking(at: .immediate)
        speaking = false
    }
}
