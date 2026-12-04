import Combine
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
    @State private var portraitRevision = UUID()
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
            AvatarOptions(avatar: $avatar, showsPreview: false)
            if let profile = library.family?.profileID {
                ParentAccessLink("用照片制作形象", systemImage: "photo") {
                    AdventurePortraitSettings(profile: profile, onChange: { portraitRevision = UUID() })
                }
                AdventurePortraitBadge(profile: profile, avatar: avatar, size: 88)
                    .id(portraitRevision)
                    .frame(maxWidth: .infinity)
            }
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
    var showsPreview = true

    var body: some View {
        VStack(spacing: 15) {
            if showsPreview { AdventureAvatarBadge(avatar: avatar, size: 128) }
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
    let profile: UUID?
    let readingLevel: Int?
    let record: (AdventureQuestion, Bool) -> Bool
    let finish: (BreakfastLevel, Double) -> Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                mapSummary
                if !progress.needsReview.isEmpty {
                    NavigationLink {
                        AdventureReviewView(terms: progress.needsReview, record: record)
                    } label: {
                        SproutTileLabel(title: "复习学过的词", symbol: "arrow.clockwise")
                    }
                    .buttonStyle(SproutButtonStyle(color: .lilac, wide: true))
                }
                ForEach(AdventureChapter.allCases) { chapter in
                    chapterCard(chapter)
                }
            }
            .padding(20)
            .frame(maxWidth: 500)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("冒险地图")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var mapSummary: some View {
        HStack(spacing: 14) {
            AdventurePortraitBadge(profile: profile, avatar: progress.avatar, size: 65,
                                   apron: progress.hasFinished(.breakfast))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Text("已完成 \(progress.completedCount) / \(BreakfastLevel.allCases.count) 关")
                    .font(.headline)
                ProgressView(value: Double(progress.completedCount), total: Double(BreakfastLevel.allCases.count))
                    .tint(.teal)
                    .accessibilityHidden(true)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 22))
    }

    private func chapterCard(_ chapter: AdventureChapter) -> some View {
        let accent = accent(for: chapter)
        let completed = chapter.levels.filter { progress.isComplete($0) }.count
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: chapter.icon)
                    .font(.title2)
                    .frame(width: 43, height: 43)
                    .background(.white.opacity(0.65), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(chapter.title)
                        .font(.system(.title3, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("\(completed) / \(chapter.levels.count) 关")
                        .font(.subheadline)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(accent.ink)
            .padding(12)
            .background(accent.surface, in: RoundedRectangle(cornerRadius: 17))
            ForEach(chapter.levels) { level in
                levelRow(level, in: chapter, accent: accent)
            }
            if progress.hasFinished(chapter) {
                Label("已解锁 " + chapter.reward, systemImage: "star.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 23))
    }

    @ViewBuilder
    private func levelRow(_ level: BreakfastLevel, in chapter: AdventureChapter, accent: SproutColor) -> some View {
        let number = (chapter.levels.firstIndex(of: level) ?? 0) + 1
        let complete = progress.isComplete(level)
        if progress.canOpen(level) {
            NavigationLink {
                BreakfastChallengeView(level: level, avatar: progress.avatar, ageBand: ageBand,
                                       profile: profile, plan: progress.plan(for: level, readingLevel: readingLevel),
                                       record: record, finish: finish)
            } label: {
                SproutTileLabel(title: "\(number). \(level.title)",
                                symbol: complete ? "checkmark.seal.fill" : level.icon)
            }
            .buttonStyle(SproutButtonStyle(color: complete ? .mint : accent, wide: true))
            .accessibilityHint(complete ? "已完成，可再玩" : "当前可挑战")
        } else {
            Label("\(number). \(level.title)", systemImage: "lock.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.leading, 15)
                .frame(minHeight: 42, alignment: .leading)
                .accessibilityHint("完成上一关后解锁")
        }
    }

    private func accent(for chapter: AdventureChapter) -> SproutColor {
        switch chapter {
        case .breakfast: .sunshine
        case .park: .mint
        case .rain: .sky
        }
    }
}

struct BreakfastChallengeView: View {
    let level: BreakfastLevel
    let avatar: AdventureAvatar
    let ageBand: LearningAgeBand?
    let profile: UUID?
    let record: (AdventureQuestion, Bool) -> Bool
    let finish: (BreakfastLevel, Double) -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var plan: AdventureLessonPlan
    @State private var page = 0
    @State private var storyRead = false
    @State private var reviewDone = false
    @State private var chosen: Int?
    @State private var tried = Set<Int>()
    @State private var elapsed = 0.0
    @State private var readingElapsed = 0.0
    @State private var started: ContinuousClock.Instant?
    @State private var readingStarted: ContinuousClock.Instant?
    @State private var message: String?
    @State private var followAlong = false

    init(level: BreakfastLevel, avatar: AdventureAvatar, ageBand: LearningAgeBand?, profile: UUID?,
         plan: AdventureLessonPlan, record: @escaping (AdventureQuestion, Bool) -> Bool,
         finish: @escaping (BreakfastLevel, Double) -> Bool) {
        self.level = level
        self.avatar = avatar
        self.ageBand = ageBand
        self.profile = profile
        self.record = record
        self.finish = finish
        _plan = State(initialValue: plan)
    }

    private var together: Bool { ageBand == .infant || ageBand == .toddler }
    private var hasReview: Bool { !together && !reviewDone && plan.review != nil }
    private var reading: Bool { !hasReview && level.isStory && !storyRead && !plan.storyPages.isEmpty }
    private var isRequestLevel: Bool { level == level.chapter.levels.dropFirst().first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !reading {
                    AdventurePortraitBadge(profile: profile, avatar: avatar, size: 92)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
                if hasReview, let review = plan.review {
                    questionView(review, isReview: true)
                } else if reading {
                    storyView
                } else if together {
                    togetherView
                } else {
                    questionView(plan.quiz, isReview: false)
                }
                if let message { Text(message).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently) }
            }
            .padding(22)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(level.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $followAlong) {
            NavigationStack {
                LearningPracticeView(sentences: [level.modelLine], contractions: LearningCatalog.shared.contractions) { _ in
                    followAlong = false
                }
            }
        }
        .onChange(of: followAlong) { _, open in
            if open { stopTiming() } else { startTiming() }
        }
        .onAppear { startTiming() }
        .onDisappear { stopTiming() }
        .onChange(of: phase) { _, next in
            if next == .active { startTiming() } else { stopTiming() }
        }
        .onChange(of: reading) { _, active in
            if active { startTiming() } else { stopReadingTiming() }
        }
    }

    private var storyView: some View {
        let text = plan.storyPages[page]
        return VStack(alignment: .leading, spacing: 16) {
            ZStack(alignment: .bottomLeading) {
                let accent = level.chapter == .rain ? SproutColor.sky : SproutColor.mint
                RoundedRectangle(cornerRadius: 26).fill(accent.surface)
                Image(systemName: plan.storyIcons.indices.contains(page) ? plan.storyIcons[page] : level.chapter.icon)
                    .font(.system(size: 55))
                    .foregroundStyle(accent.ink.opacity(0.88))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(.trailing, 28)
                    .accessibilityHidden(true)
                AdventurePortraitBadge(profile: profile, avatar: avatar, size: 100)
                    .padding(17)
                    .accessibilityHidden(true)
            }
            .frame(height: 165)
            Text("第 \(page + 1) 页，共 \(plan.storyPages.count) 页")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(.title2, design: .rounded, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            AdventureSpeakButton(text: text)
                .id(page)
            if page > 0 {
                Button("上一页", systemImage: "arrow.left") { page -= 1 }
                    .buttonStyle(SproutButtonStyle(color: .sky, wide: true))
            }
            Button(page + 1 == plan.storyPages.count ? "读完绘本" : "下一页", systemImage: "arrow.right") {
                if page + 1 == plan.storyPages.count {
                    stopReadingTiming()
                    storyRead = true
                } else {
                    page += 1
                }
            }
            .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 23))
    }

    private var togetherView: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("一起做").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(level.togetherPrompt).font(.title3)
            AdventureSpeakButton(text: level.modelLine)
            Button("一起做完了", systemImage: "checkmark.circle.fill", action: complete)
                .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
        }
    }

    private func questionView(_ question: AdventureQuestion, isReview: Bool) -> some View {
        let solved = chosen == question.correct
        return VStack(alignment: .leading, spacing: 14) {
            if isReview {
                Label("先练一个学过的词", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(question.prompt).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            AdventureSpeakButton(text: question.modelLine).id(question.id)
            ForEach(question.items.indices, id: \.self) { index in
                Button {
                    guard record(question, index == question.correct) else {
                        message = "这次练习未能保存，请重试。"
                        return
                    }
                    message = nil
                    chosen = index
                    tried.insert(index)
                } label: {
                    HStack {
                        Text(question.items[index])
                        Spacer(minLength: 0)
                        if solved && index == question.correct {
                            Image(systemName: "checkmark.circle.fill").accessibilityLabel("正确")
                        } else if tried.contains(index) {
                            Image(systemName: "xmark.circle").accessibilityLabel("再试一次")
                        }
                    }
                    .multilineTextAlignment(.leading)
                }
                .buttonStyle(SproutButtonStyle(color: solved && index == question.correct ? .mint : .sky, wide: true,
                                               selected: chosen == index))
                .disabled(solved || tried.contains(index))
            }
            if !solved && (!tried.isEmpty || plan.tier == .guided) {
                Text(question.hint)
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if solved {
                if isReview {
                    Button("继续本关", systemImage: "arrow.right") {
                        chosen = nil
                        tried.removeAll()
                        reviewDone = true
                    }
                    .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                } else {
                    if isRequestLevel {
                        Button("试试跟读（可选）", systemImage: "waveform") { followAlong = true }
                            .buttonStyle(SproutButtonStyle(color: .sky, wide: true))
                    }
                    Button("完成这一关", systemImage: "star.fill", action: complete)
                        .buttonStyle(SproutButtonStyle(color: .mint, wide: true))
                }
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 23))
    }

    private func startTiming() {
        guard phase == .active, !followAlong else { return }
        if started == nil { started = .now }
        if reading && readingStarted == nil { readingStarted = .now }
    }

    private func stopReadingTiming() {
        if let readingStarted { readingElapsed += seconds(since: readingStarted) }
        readingStarted = nil
    }

    private func stopTiming() {
        if let started { elapsed += seconds(since: started) }
        started = nil
        stopReadingTiming()
    }

    private func seconds(since start: ContinuousClock.Instant) -> Double {
        let span = start.duration(to: .now).components
        return Double(span.seconds) + Double(span.attoseconds) / 1e18
    }

    private func complete() {
        stopTiming()
        if finish(level, level.isStory ? readingElapsed : elapsed) {
            dismiss()
        } else {
            message = "关卡进度暂未保存，请再试一次。"
            startTiming()
        }
    }
}

struct AdventureSpeakButton: View {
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
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { note in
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
