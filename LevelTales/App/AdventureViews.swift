import AVFoundation
import SwiftUI

@MainActor
struct AdventureOnboardingView: View {
    @ObservedObject var library: LibraryStore
    let onFinish: (AdventureProgress) -> Bool
    @ObservedObject private var family = FamilyVoiceClient.shared
    @State private var step = 0
    @State private var name = ""
    @State private var ageBand: LearningAgeBand?
    @State private var experience: AdventureExperience = .unsure
    @State private var avatar = AdventureAvatar()
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                switch step {
                case 0: entry
                case 1: basics
                default: character
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .padding(24)
            .frame(maxWidth: 500)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("开启英语冒险")
        .onChange(of: family.isParentSession) { _, signedIn in
            if !signedIn && FamilySignInView.isConfigured { step = 0 }
        }
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Spacer()
                AdventureAvatarBadge(avatar: avatar, size: 124)
                Spacer()
            }
            Text("准备好，和主人公一起闯关")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text("请家长先登录，帮孩子设置学习档案。").foregroundStyle(.secondary)
            if family.isParentSession {
                Button("继续填写档案", systemImage: "arrow.right", action: beginProfile)
                    .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
            } else {
                NavigationLink {
                    FamilySignInView()
                } label: {
                    SproutTileLabel(title: "家长登录", symbol: "person.crop.circle")
                }
                .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                if !FamilySignInView.isConfigured {
                    Text("这个测试版本还没有连接 Apple 登录服务，可以先在本机体验。")
                        .font(.footnote).foregroundStyle(.secondary)
                    ParentAccessLink("家长开启本机体验", systemImage: "iphone") {
                        LocalAdventureConfirmation(begin: beginProfile)
                    }
                }
            }
        }
    }

    private func beginProfile() {
        name = library.family?.nickname ?? ""
        ageBand = library.learningAgeBand
        problem = nil
        step = 1
    }

    private var basics: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("孩子的学习档案").font(.title.bold())
            TextField("昵称（可选）", text: $name)
                .textInputAutocapitalization(.never)
                .textFieldStyle(.roundedBorder)
            Picker("年龄段", selection: $ageBand) {
                Text("请选择年龄段").tag(nil as LearningAgeBand?)
                ForEach(LearningAgeBand.allCases) { Text($0.title).tag(Optional($0)) }
            }
            Picker("英语基础", selection: $experience) {
                ForEach(AdventureExperience.allCases) { Text($0.label).tag($0) }
            }
            Text("年龄段用于选择陪伴或独立挑战。之后仍可在家长空间做英语定级。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("选择主人公", systemImage: "arrow.right") { step = 2 }
                .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                .disabled(ageBand == nil)
        }
    }

    private var character: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("选择你的主人公").font(.title.bold())
            AvatarOptions(avatar: $avatar)
            Button("开始第一章", systemImage: "flag.fill") {
                guard let ageBand, library.family != nil,
                      !FamilySignInView.isConfigured || family.isParentSession else { return }
                library.saveAdventureProfile(name: name, ageBand: ageBand)
                if let message = library.message {
                    problem = message
                } else if !onFinish(AdventureProgress(experience: experience, avatar: avatar)) {
                    problem = "无法保存关卡档案，请重试。"
                }
            }
            .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
            Button("返回档案") { step = 1 }
        }
    }
}

private struct LocalAdventureConfirmation: View {
    @Environment(\.dismiss) private var dismiss
    let begin: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("本机体验").font(.title.bold())
            Text("档案、角色和关卡进度保存在这台设备上。")
            Button("开始设置") {
                dismiss()
                begin()
            }
            .buttonStyle(SproutButtonStyle(color: .sky, wide: true))
        }
        .padding()
    }
}

struct AdventureAvatarBadge: View {
    let avatar: AdventureAvatar
    let size: CGFloat
    var apron = false

    private var shirt: Color {
        switch avatar.outfit {
        case .mint: Color(red: 0.36, green: 0.66, blue: 0.49)
        case .sky: Color(red: 0.38, green: 0.59, blue: 0.82)
        case .coral: Color(red: 0.92, green: 0.48, blue: 0.40)
        }
    }

    var body: some View {
        Canvas { context, canvas in
            let d = min(canvas.width, canvas.height)
            let skin = Color(red: 1, green: 0.78, blue: 0.60)
            let hair = Color(red: 0.26, green: 0.16, blue: 0.22)
            let ink = Color(red: 0.29, green: 0.19, blue: 0.25)
            func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
                context.fill(Path(ellipseIn: CGRect(x: x*d, y: y*d, width: w*d, height: h*d)), with: .color(color))
            }
            oval(0, 0, 1, 1, shirt.opacity(0.24))
            oval(0.28, 0.68, 0.44, 0.30, shirt)
            if apron {
                oval(0.38, 0.76, 0.24, 0.19, .white.opacity(0.8))
                oval(0.47, 0.81, 0.06, 0.05, .orange)
            }
            if avatar.hair == .bun { oval(0.41, 0.08, 0.24, 0.22, hair) }
            oval(0.24, 0.22, 0.52, 0.48, hair)
            oval(0.25, 0.48, 0.12, 0.13, skin)
            oval(0.63, 0.48, 0.12, 0.13, skin)
            oval(0.29, 0.34, 0.42, 0.40, skin)
            switch avatar.hair {
            case .curls:
                for x in [0.29, 0.38, 0.49, 0.59] as [CGFloat] { oval(x, 0.25, 0.15, 0.16, hair) }
            case .fringe: oval(0.28, 0.28, 0.43, 0.13, hair)
            case .bun: oval(0.30, 0.28, 0.39, 0.10, hair)
            }
            oval(0.39, 0.49, 0.040, 0.056, ink)
            oval(0.57, 0.49, 0.040, 0.056, ink)
            oval(0.34, 0.57, 0.07, 0.04, .pink.opacity(0.45))
            oval(0.60, 0.57, 0.07, 0.04, .pink.opacity(0.45))
            var smile = Path()
            smile.move(to: CGPoint(x: 0.44*d, y: 0.60*d))
            smile.addQuadCurve(to: CGPoint(x: 0.56*d, y: 0.60*d), control: CGPoint(x: 0.50*d, y: 0.68*d))
            context.stroke(smile, with: .color(ink), style: StrokeStyle(lineWidth: d*0.013, lineCap: .round))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct AvatarOptions: View {
    @Binding var avatar: AdventureAvatar

    var body: some View {
        VStack(spacing: 15) {
            AdventureAvatarBadge(avatar: avatar, size: 128)
            Picker("发型", selection: $avatar.hair) {
                ForEach(AdventureAvatar.Hair.allCases) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented)
            Picker("服装颜色", selection: $avatar.outfit) {
                ForEach(AdventureAvatar.Outfit.allCases) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented)
        }
        .frame(maxWidth: .infinity)
    }
}

struct AdventureAvatarView: View {
    @Environment(\.dismiss) private var dismiss
    @State var avatar: AdventureAvatar
    let save: (AdventureAvatar) -> Bool
    @State private var didFail = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                AvatarOptions(avatar: $avatar)
                Button("保存角色", systemImage: "checkmark.circle.fill") {
                    if save(avatar) { dismiss() } else { didFail = true }
                }
                .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                if didFail { Text("未能保存角色，请重试。").foregroundStyle(.red) }
            }.padding(24)
        }
        .navigationTitle("我的角色")
    }
}

struct BreakfastMapView: View {
    @Binding var progress: AdventureProgress
    let ageBand: LearningAgeBand?
    let finish: (BreakfastLevel, Double) -> Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                AdventureAvatarBadge(avatar: progress.avatar, size: 96, apron: progress.next == nil)
                    .frame(maxWidth: .infinity)
                ProgressView(value: Double(progress.completedCount), total: Double(BreakfastLevel.allCases.count))
                    .accessibilityLabel("已完成 \(progress.completedCount) 关")
                ForEach(BreakfastLevel.allCases) { level in
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: progress.isComplete(level) ? "checkmark.circle.fill" : "circle.inset.filled")
                            .foregroundStyle(progress.canOpen(level) ? Color.teal : Color.secondary)
                            .font(.title3)
                            .accessibilityHidden(true)
                        if progress.canOpen(level) {
                        NavigationLink {
                            BreakfastChallengeView(level: level, avatar: progress.avatar, ageBand: ageBand,
                                                   experience: progress.experience, finish: finish)
                        } label: {
                            SproutTileLabel(title: "\(level.rawValue + 1). \(level.title)", symbol: progress.isComplete(level) ? "checkmark.seal.fill" : level.icon)
                        }
                        .buttonStyle(SproutButtonStyle(color: progress.isComplete(level) ? .mint : .sunshine, wide: true))
                        .accessibilityHint(progress.isComplete(level) ? "已完成，可再玩" : "下一关")
                        } else {
                            Label("\(level.rawValue + 1). \(level.title)", systemImage: "lock.fill")
                                .font(.headline).foregroundStyle(.secondary)
                                .padding(13).accessibilityHint("完成上一关后解锁")
                        }
                    }
                }
                if progress.next == nil {
                    Label("早餐章已完成，获得小厨师围裙。", systemImage: "star.circle.fill")
                        .font(.headline).padding(.vertical, 6)
                }
            }
            .padding(20)
            .frame(maxWidth: 500)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("早餐小厨房")
    }
}

struct BreakfastChallengeView: View {
    let level: BreakfastLevel
    let avatar: AdventureAvatar
    let ageBand: LearningAgeBand?
    let experience: AdventureExperience
    let finish: (BreakfastLevel, Double) -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var page = 0
    @State private var storyRead = false
    @State private var storySeconds: Double?
    @State private var incorrect = false
    @State private var solved = false
    @State private var elapsed = 0.0
    @State private var started: ContinuousClock.Instant?
    @State private var message: String?
    @State private var followAlong = false

    private var together: Bool { ageBand == .infant || ageBand == .toddler }
    private var story: [String] { LibraryTemplate.breakfast.pages }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                AdventureAvatarBadge(avatar: avatar, size: 100)
                    .frame(maxWidth: .infinity)
                if level == .story && !storyRead {
                    Image(systemName: [BreakfastLevel.cup.icon, BreakfastLevel.request.icon, BreakfastLevel.share.icon][page])
                        .font(.system(size: 50))
                        .foregroundStyle(.teal)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                    Text(story[page]).font(.system(.title, design: .rounded, weight: .bold))
                    AdventureSpeakButton(text: story[page])
                    Button(page + 1 == story.count ? "读完早餐绘本" : "下一页", systemImage: "arrow.right") {
                        if page + 1 == story.count {
                            stopTiming()
                            storySeconds = elapsed
                            storyRead = true
                        } else {
                            page += 1
                        }
                    }
                    .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                } else if together {
                    Text(level.togetherPrompt).font(.title3)
                    AdventureSpeakButton(text: level.modelLine)
                    Button("一起做完了", systemImage: "checkmark.circle.fill", action: complete)
                        .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                } else {
                    quiz
                }
                if let message { Text(message).foregroundStyle(.red) }
            }
            .padding(22)
            .frame(maxWidth: 520).frame(maxWidth: .infinity)
        }
        .navigationTitle(level.title)
        .sheet(isPresented: $followAlong) {
            NavigationStack {
                LearningPracticeView(sentences: [level.modelLine], contractions: LearningCatalog.shared.contractions) { _ in
                    followAlong = false
                }
            }
        }
        .onChange(of: followAlong) { _, open in
            if open { stopTiming() } else if phase == .active { started = .now }
        }
        .onAppear { if phase == .active { started = .now } }
        .onDisappear { stopTiming() }
        .onChange(of: phase) { _, next in
            if next == .active { started = .now } else { stopTiming() }
        }
    }

    private var options: (prompt: String, items: [String], correct: Int, hint: String) {
        switch level {
        case .cup: ("听一听，哪个是 cup？", ["🍎 苹果", "☕ 杯子", "🥣 碗"], 1, "Cup 是用来喝水的杯子。")
        case .request: ("想请朋友给你一点水，可以说哪一句？", ["Water, please.", "Good night.", "It is red."], 0, "想想礼貌地请求时，可以在后面说 please。")
        case .story: ("故事里，主人公看到的是什么？", ["🧸 玩具", "📚 书", "☕ 杯子"], 2, "开头说的是 Here is a cup.")
        case .share: ("你递水给朋友时，可以说哪一句？", ["Good night.", "Here you are.", "I see a cat."], 1, "Here you are. 是把东西递给别人时说的「给你」。")
        }
    }

    private var quiz: some View {
        let question = options
        return VStack(alignment: .leading, spacing: 14) {
            Text(question.prompt).font(.title2.bold())
            AdventureSpeakButton(text: level.modelLine)
            ForEach(question.items.indices, id: \.self) { index in
                Button(question.items[index]) {
                    solved = index == question.correct
                    incorrect = !solved
                }
                .buttonStyle(SproutButtonStyle(color: SproutColor.allCases[index], wide: true,
                                               selected: solved && index == question.correct))
                .disabled(solved)
            }
            if incorrect || (experience == .beginner && !solved) {
                Text(question.hint).font(.callout).foregroundStyle(.secondary)
            }
            if solved {
                if level == .request {
                    Button("试试跟读（可选）", systemImage: "waveform") { followAlong = true }
                        .buttonStyle(SproutButtonStyle(color: .sky, wide: true))
                }
                Button("完成这一关", systemImage: "star.fill", action: complete)
                    .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
            }
        }
    }

    private func stopTiming() {
        if let started {
            let span = started.duration(to: .now).components
            elapsed += Double(span.seconds) + Double(span.attoseconds) / 1e18
        }
        started = nil
    }

    private func complete() {
        stopTiming()
        if finish(level, storySeconds ?? elapsed) { dismiss() }
        else { message = "关卡进度暂未保存，请再试一次。" }
    }
}

struct AdventureReportView: View {
    let progress: AdventureProgress

    var body: some View {
        List {
            Section {
                LabeledContent("早餐小厨房", value: "\(progress.completedCount) / 4 关")
                LabeledContent("初始英语基础", value: progress.experience.label)
            }
            Section("已完成的关卡") {
                if (progress.milestones ?? []).isEmpty { Text("完成第一关后会出现学习记录。") }
                ForEach(progress.milestones ?? []) { item in
                    LabeledContent(item.level.title, value: item.date.formatted(date: .abbreviated, time: .omitted))
                }
            }
        }
        .navigationTitle("闯关记录")
    }
}

private struct AdventureSpeakButton: View {
    let text: String
    @State private var narrator = DevicePageNarrator()
    @State private var work: Task<Void, Never>?
    @State private var token: UUID?
    @State private var unavailable = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button(work == nil ? "听英语" : "停止播放", systemImage: work == nil ? "speaker.wave.2.fill" : "stop.fill") {
                if work != nil { stop(); return }
                let request = UUID()
                token = request
                unavailable = false
                work = Task {
                    defer {
                        if token == request {
                            work = nil
                            token = nil
                            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                        }
                    }
                    do {
                        let session = AVAudioSession.sharedInstance()
                        try session.setCategory(.playback, mode: .spokenAudio)
                        try session.setActive(true)
                        try await narrator.speak(text, language: "en-US")
                    } catch is CancellationError {} catch {
                        if token == request { unavailable = true }
                    }
                }
            }
            .buttonStyle(SproutButtonStyle(color: .sky))
            if unavailable { Text("可请家长朗读：\(text)").font(.footnote) }
        }
        .onDisappear(perform: stop)
        .onChange(of: text) { stop() }
        .onChange(of: phase) { _, value in if value != .active { stop() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                stop()
            }
        }
    }

    private func stop() {
        guard token != nil else { return }
        token = nil
        work?.cancel()
        work = nil
        narrator.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
