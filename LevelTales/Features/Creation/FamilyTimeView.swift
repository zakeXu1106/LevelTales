import Foundation
import SwiftUI

struct FamilyTimeView: View {
    let theme: SproutTheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var session = FamilyTimeSession()
    @State private var now = ContinuousClock.now
    @State private var confirmEnd = false

    private var seconds: Int { session.seconds(at: now) }
    private var done: Bool { seconds == 0 }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Label("只属于我们的十分钟", systemImage: "leaf.fill")
                    .font(.headline).foregroundStyle(theme.accent)
                if done {
                    sampleArt("Family/Baby/TenMinutes/together.jpg")
                        .accessibilityLabel("小兔子和小蜗牛依偎在一起")
                    Text("“等一下，我还没抱够呢。”").font(SproutTheme.heading)
                    Text("十分钟到了，拥抱可以再久一点。")
                    Button("回到故事") { dismiss() }.buttonStyle(ReadAlongJelly(tone: .honey))
                } else {
                    sandglass
                    Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                        .font(.system(size: 49, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .accessibilityLabel("还剩\(seconds / 60)分\(seconds % 60)秒")
                    Text(session.paused ? "沙漏躺下啦，时间会等我们。" : "这十分钟听你的。想一起做什么？")
                        .font(SproutTheme.heading)
                    Text(session.paused ? "准备好就扶起沙漏，接着刚才的时间。" : "可以把手机放在一旁。锁屏也会计时，结束时不会响铃。")
                        .font(.subheadline).foregroundStyle(theme.secondary)
                    Button {
                        now = .now
                        session.toggle(at: now)
                    } label: {
                        Label(session.paused ? "扶起沙漏，继续" : "让沙漏躺下，暂停",
                              systemImage: session.paused ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity)
                    }.buttonStyle(ReadAlongJelly(tone: .honey))
                    Button("提前结束") { confirmEnd = true }.frame(minHeight: 44)
                }
            }
            .frame(maxWidth: 480).padding(24).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .multilineTextAlignment(.center)
        .fontDesign(.rounded)
        .foregroundStyle(theme.ink)
        .tint(theme.accent)
        .background(theme.background.ignoresSafeArea())
        .environment(\.sproutTheme, theme)
        .preferredColorScheme(theme.scheme)
        .interactiveDismissDisabled(!done)
        .confirmationDialog("提前结束这次陪伴吗？", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("结束这次陪伴", role: .destructive) { dismiss() }
            Button("留下来", role: .cancel) {}
        }
        .task(id: phase == .active && !session.paused) {
            guard phase == .active, !session.paused else { return }
            now = .now
            while !Task.isCancelled && !done {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { now = .now }
            }
        }
    }

    private var sandglass: some View {
        let fraction = CGFloat(seconds) / 600
        return ZStack {
            Circle().fill(theme.cream)
            // Both chambers share the same silhouette, mirrored around the waist.
            ZStack {
                ForEach([false, true], id: \.self) { top in
                    VStack(spacing: 0) {
                        Capsule().fill(SproutTheme.hex(0xA35932)).frame(width: 100, height: 12)
                        ZStack(alignment: top ? .bottom : .top) {
                            Rectangle().fill(.white.opacity(0.9))
                            Rectangle().fill(SproutTheme.hex(0xF7AF37))
                                .frame(height: 58 * (top ? fraction : 1 - fraction))
                        }
                        .frame(width: 80, height: 60, alignment: top ? .bottom : .top)
                        .clipShape(SandChamber())
                        .overlay { SandChamber().stroke(SproutTheme.hex(0xC88F59), lineWidth: 2) }
                        Color.clear.frame(height: 72)
                    }
                    .rotationEffect(.degrees(top ? 0 : 180))
                }
                if !session.paused {
                    Capsule().fill(SproutTheme.hex(0xF7AF37)).frame(width: 3, height: 61)
                        .offset(y: 29)
                }
            }.rotationEffect(.degrees(session.paused ? 90 : 0))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: session.paused)
        }.frame(width: 188, height: 188).accessibilityHidden(true)
    }
}

private struct SandChamber: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: rect.width, y: 0))
        p.addCurve(to: CGPoint(x: rect.midX + 3, y: rect.height),
                   control1: CGPoint(x: rect.width, y: rect.midY),
                   control2: CGPoint(x: rect.midX + 3, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.midX - 3, y: rect.height))
        p.addCurve(to: .zero, control1: CGPoint(x: rect.midX - 3, y: rect.midY),
                   control2: CGPoint(x: 0, y: rect.midY))
        return p
    }
}
