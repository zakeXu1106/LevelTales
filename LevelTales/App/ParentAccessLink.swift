import SwiftUI
import LocalAuthentication

@MainActor
final class ParentSession: ObservableObject {
    @Published private(set) var isOpen = false
    @Published private(set) var verificationDeferred: UUID?
    private var policy = ParentSessionPolicy()
    private var expiry: Task<Void, Never>?
    private var retryAfter: ContinuousClock.Instant?

    var canAttempt: Bool { retryAfter.map { ContinuousClock.now >= $0 } ?? true }

    func deferVerification() {
        lock()
        retryAfter = .now.advanced(by: .seconds(30))
        verificationDeferred = UUID()
    }

    func unlock() {
        policy.unlock(at: .now)
        isOpen = true
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled { self?.refresh() }
        }
    }

    func sceneChanged(_ phase: ScenePhase) {
        switch phase {
        case .background: policy.background(at: .now)
        case .active: policy.resume(at: .now)
        default: break
        }
        refresh()
    }

    func refresh() {
        isOpen = policy.isOpen(at: .now)
    }

    func lock() {
        expiry?.cancel()
        expiry = nil
        policy = ParentSessionPolicy()
        isOpen = false
    }
}

struct ParentAccessLink<Destination: View>: View {
    let title: String
    let systemImage: String
    let iconOnly: Bool
    let readAlongTone: SproutTone?
    let featureDetail: String?
    let mascot: SproutPose?
    let sheetTheme: SproutTheme?
    @ViewBuilder let destination: () -> Destination
    @EnvironmentObject private var session: ParentSession
    @Environment(\.scenePhase) private var scene
    @State private var presented = false
    @State private var showRetry = false

    init(_ title: String, systemImage: String, iconOnly: Bool = false,
         readAlongTone: SproutTone? = nil, featureDetail: String? = nil, mascot: SproutPose? = nil, sheetTheme: SproutTheme? = nil,
         @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title
        self.systemImage = systemImage
        self.destination = destination
        self.iconOnly = iconOnly
        self.readAlongTone = readAlongTone
        self.featureDetail = featureDetail
        self.mascot = mascot
        self.sheetTheme = sheetTheme
    }

    var body: some View {
        styledButton.sheet(isPresented: $presented) { parentSheet }
            .alert("稍后再试", isPresented: $showRetry) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("请回到当前页面，稍等 30 秒再请家长验证。")
            }
    }

    @ViewBuilder private var styledButton: some View {
        if let readAlongTone { gateButton.buttonStyle(ReadAlongJelly(tone: readAlongTone)) }
        else { gateButton }
    }

    private var gateButton: some View {
        Button {
            SproutFeedback.shared.stopPrompt()
            session.refresh()
            if session.canAttempt { presented = true }
            else { showRetry = true }
        } label: {
            if iconOnly {
                Label(title, systemImage: systemImage).labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
            } else if let featureDetail {
                HStack(spacing: 10) {
                    if let mascot {
                        SproutMascot(pose: mascot, size: 44)
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: systemImage).font(.system(size: 15, weight: .semibold))
                                    .rotationEffect(.degrees(-18)).accessibilityHidden(true)
                            }
                    }
                    else { Image(systemName: systemImage).font(.title2).accessibilityHidden(true) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(SproutTheme.bookTitle)
                        Text(featureDetail).font(SproutTheme.meta)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "lock.fill").font(.caption).accessibilityHidden(true)
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            } else { Label(title, systemImage: systemImage) }
        }
    }

    private var parentSheet: some View {
        Group {
            if session.isOpen {
                NavigationStack {
                    destination()
                        .scrollContentBackground(.hidden)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { presented = false }
                                    .foregroundStyle(sheetTheme?.ink ?? SproutTheme.parentAccent)
                            }
                        }
                }
            } else {
                ParentChallenge(title: title, cancel: { presented = false }, unlock: session.unlock) {
                    presented = false
                    session.deferVerification()
                }
            }
        }
        .environment(\.sproutTheme, sheetTheme ?? .day)
        .tint(sheetTheme?.ink ?? SproutTheme.parentAccent)
        .buttonStyle(.automatic)
        .presentationBackground(sheetTheme?.background ?? SproutTheme.parentBackground)
        .preferredColorScheme(sheetTheme?.scheme ?? .light)
        .privacySensitive()
        .overlay {
            if scene == .background {
                Rectangle().fill(.background).ignoresSafeArea()
            }
        }
    }
}

private struct ParentChallenge: View {
    let title: String
    let cancel: () -> Void
    let unlock: () -> Void
    let stop: () -> Void
    @State private var left = Int.random(in: 5...12)
    @State private var right = Int.random(in: 4...13)
    @State private var answer = ""
    @State private var attempts = ParentChallengeAttempts()
    @State private var verifying = false
    @State private var showMath = false
    @State private var authentication: LAContext?
    @State private var notice = ""
    @FocusState private var typing: Bool
    @State private var checkTask: Task<Void, Never>?
    @AccessibilityFocusState private var focusRetry: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: "lock.shield.fill").font(.largeTitle)
                        .foregroundStyle(SproutTheme.day.accent).accessibilityHidden(true)
                    Text("请把手机交给家长").font(.title2.bold())
                    Text("即将打开「\(title)」。验证后，5 分钟内可继续使用家长功能。")
                        .multilineTextAlignment(.center).font(.subheadline)
                    if !showMath {
                        Button(action: authenticate) {
                            Label("使用设备验证", systemImage: "lock.open")
                                .frame(maxWidth: .infinity)
                        }.buttonStyle(ReadAlongJelly(tone: .honey)).disabled(verifying)
                        if !notice.isEmpty { Text(notice).font(.footnote) }
                        Button("改用算术题") { showMath = true; typing = true }
                            .frame(minHeight: 44).disabled(verifying)
                    } else {
                        Text("\(left) × \(right) = ?").font(.largeTitle.monospacedDigit())
                        TextField("输入答案", text: $answer)
                            .keyboardType(.numberPad).focused($typing)
                            .multilineTextAlignment(.center).font(.title2)
                            .onChange(of: answer) { answer = String(answer.filter { $0.isNumber }.prefix(3)) }
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 180)
                            .accessibilityLabel("输入答案")
                        if attempts.failures > 0 && !verifying {
                            Text("答案不正确，再试一次。")
                                .accessibilityFocused($focusRetry)
                        }
                        Button(action: submit) {
                            if verifying {
                                HStack { ProgressView(); Text("正在验证") }
                            } else {
                                Text(attempts.failures == 0 ? "验证" : "重试")
                            }
                        }
                        .buttonStyle(ReadAlongJelly(tone: .honey, compact: true))
                        .frame(minHeight: 48)
                        .disabled(verifying || Int(answer) == nil)
                    }
                    Text("设备验证使用面容 ID、触控 ID 或设备密码。请由家长操作。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(24)
                .modifier(SproutCard())
                .padding(18)
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
            }
            .background(SproutTheme.day.background.ignoresSafeArea())
            .foregroundStyle(SproutTheme.day.ink)
            .environment(\.colorScheme, .light)
            .navigationTitle("家长验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: cancel) }
            }
        }
        .task {
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            stop()
        }
        .onDisappear {
            checkTask?.cancel()
            authentication?.invalidate()
            authentication = nil
        }
    }

    private func authenticate() {
        guard !verifying else { return }
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            showMath = true
            typing = true
            return
        }
        authentication = context
        verifying = true
        checkTask = Task { @MainActor in
            let success = (try? await context.evaluatePolicy(.deviceOwnerAuthentication,
                localizedReason: "打开小芽伴读的家长功能")) == true
            guard !Task.isCancelled, authentication === context else { return }
            authentication = nil
            verifying = false
            if success { unlock() }
            else { notice = "未完成验证，可以重试或改用算术题。" }
        }
    }

    private func submit() {
        guard !verifying, let submitted = Int(answer) else { return }
        verifying = true
        checkTask = Task {
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            verifying = false
            switch attempts.submit(correct: submitted == left * right) {
            case .passed: unlock()
            case .locked: stop()
            case .retry:
                let next = left == 12 ? 5 : left + 1
                left = next
                right = .random(in: 4...13)
                answer = ""
                focusRetry = true
            }
        }
    }
}
