import SwiftUI

@MainActor
final class ParentSession: ObservableObject {
    @Published private(set) var isOpen = false
    private var policy = ParentSessionPolicy()
    private var expiry: Task<Void, Never>?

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
    @ViewBuilder let destination: () -> Destination
    @EnvironmentObject private var session: ParentSession
    @Environment(\.scenePhase) private var scene
    @State private var presented = false

    init(_ title: String, systemImage: String, iconOnly: Bool = false,
         readAlongTone: SproutTone? = nil, @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title
        self.systemImage = systemImage
        self.destination = destination
        self.iconOnly = iconOnly
        self.readAlongTone = readAlongTone
    }

    var body: some View {
        styledButton
        .sheet(isPresented: $presented) {
            parentSheet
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
            presented = true
        } label: {
            if iconOnly {
                Label(title, systemImage: systemImage).labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
            } else { Label(title, systemImage: systemImage) }
        }
    }

    private var parentSheet: some View {
            Group {
                if session.isOpen {
                    NavigationStack {
                        destination()
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("关闭") { presented = false }
                                }
                            }
                    }
                } else {
                    ParentChallenge(cancel: { presented = false }, unlock: session.unlock)
                }
            }
            .environment(\.sproutTheme, .day)
            .tint(SproutTheme.parentAccent)
            .presentationBackground(SproutTheme.parentBackground)
            .privacySensitive()
            .overlay {
                if scene != .active {
                    Rectangle().fill(.background).ignoresSafeArea()
                }
            }
    }
}

private struct ParentChallenge: View {
    let cancel: () -> Void
    let unlock: () -> Void
    @State private var held = false
    @State private var pressing = false
    @State private var left = Int.random(in: 3...9)
    @State private var right = Int.random(in: 2...9)
    @State private var answer = ""
    @State private var incorrect = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                if held {
                    Text("\(left) + \(right) = ?").font(.largeTitle.monospacedDigit())
                    TextField("输入答案", text: $answer)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 180)
                    Button("进入家长空间", action: check)
                        .buttonStyle(.borderedProminent)
                        .disabled(answer.isEmpty)
                    if incorrect { Text("请试试这道新题。") }
                } else {
                    Image(systemName: "hand.tap.fill")
                        .font(.largeTitle)
                        .frame(width: 96, height: 96)
                        .background(pressing ? Color.green.opacity(0.4) : Color.green.opacity(0.15), in: Circle())
                        .onLongPressGesture(minimumDuration: 2) { held = true } onPressingChanged: { pressing = $0 }
                        .accessibilityLabel("长按两秒，开始家长验证")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { held = true }
                    Text("请家长长按两秒后回答问题。")
                }
            }
            .padding()
            .navigationTitle("家长验证")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: cancel) }
            }
            .sensoryFeedback(.error, trigger: incorrect) { _, new in new }
        }
    }

    private func check() {
        if Int(answer) == left + right {
            unlock()
        } else {
            left = .random(in: 3...9)
            right = .random(in: 2...9)
            answer = ""
            incorrect = true
        }
    }
}
