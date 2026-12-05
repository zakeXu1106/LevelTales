import AVFoundation
import SwiftUI
import UIKit

enum SproutTheme: Equatable {
    case day, bedtime

    var background: Color { self == .day ? Self.hex(0xFFF7EA) : Self.hex(0x232C5B) }
    var card: Color { self == .day ? .white : Self.hex(0x2E3A73) }
    var ink: Color { self == .day ? Self.hex(0x3E3A34) : Self.hex(0xEDF0FF) }
    var secondary: Color { self == .day ? Self.hex(0x6A6155) : Self.hex(0xBCC5E8) }
    var outline: Color { self == .day ? Self.hex(0xF3E5CB) : Self.hex(0x49548B) }
    var green: Color { self == .day ? Self.hex(0x43C465) : Self.hex(0xFFD66B) }
    var greenEdge: Color { self == .day ? Self.hex(0x2F9E4F) : Self.hex(0xBA9251) }
    var orange: Color { self == .day ? Self.hex(0xFF9F2E) : green }
    var star: Color { self == .day ? Self.hex(0xFFC93C) : green }
    var chinese: Color { Self.hex(self == .day ? 0xFF7A59 : 0xD98A76) }
    var english: Color { Self.hex(self == .day ? 0x3FA7FF : 0x7FA8D9) }
    var ai: Color { Self.hex(self == .day ? 0x9B7EDE : 0x9180BA) }
    var cream: Color { self == .day ? Self.hex(0xFFEDCB) : card }
    var sky: Color { self == .day ? Self.hex(0xE8F6FF) : card }
    var shadow: Color { self == .day ? Self.hex(0x7A4A12).opacity(0.14) : .clear }
    var homeAction: Color { Self.hex(self == .day ? 0xFFD66B : 0xE2C77E) }
    var secondarySurface: Color { Self.hex(self == .day ? 0xEAF0F7 : 0x2E3A73) }
    var selectionSurface: Color { Self.hex(self == .day ? 0xDAF0DE : 0x315750) }
    var scheme: ColorScheme { self == .day ? .light : .dark }
    var bedtimeShelf: Color { self == .day ? Self.hex(0x46578A) : green }

    func color(for topic: ReadAlongTopic) -> Color {
        switch topic {
        case .bedtime: bedtimeShelf
        case .animals: orange
        case .habits: green
        case .adventure: english
        }
    }

    static let parentBackground = hex(0xF7F7F5)
    static let parentAccent = hex(0x2F7D4F)

    enum Radius { static let section: CGFloat = 24; static let book: CGFloat = 16 }
    enum Size { static let primary: CGFloat = 64; static let secondary: CGFloat = 48 }
    static let heading = Font.system(size: 23, weight: .bold, design: .rounded)
    static let bookTitle = Font.system(size: 17, weight: .semibold, design: .rounded)
    static let meta = Font.system(size: 13, weight: .medium, design: .rounded)

    static func hex(_ rgb: UInt32) -> Color {
        Color(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

private struct SproutThemeKey: EnvironmentKey { static let defaultValue = SproutTheme.day }
extension EnvironmentValues {
    var sproutTheme: SproutTheme {
        get { self[SproutThemeKey.self] }
        set { self[SproutThemeKey.self] = newValue }
    }
}

enum SproutTone { case green, orange, purple }

struct ReadAlongJelly: ButtonStyle {
    var tone: SproutTone = .green
    var compact = false
    @Environment(\.sproutTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    private var fill: Color {
        switch tone { case .green: theme.green; case .orange: theme.orange; case .purple: theme.ai }
    }

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .padding(.horizontal, compact ? 14 : 22)
            .frame(minHeight: compact ? SproutTheme.Size.secondary - 4 : SproutTheme.Size.primary - 4)
            .foregroundStyle(SproutTheme.hex(0x28251C))
            .background(fill, in: Capsule())
            .offset(y: pressed ? 4 : 0)
            .padding(.bottom, 4)
            .background(tone == .green ? theme.greenEdge : fill.opacity(0.68), in: Capsule())
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .opacity(enabled ? 1 : 0.48)
            .animation(reduceMotion ? nil : .spring(response: theme == .bedtime ? 0.14 : 0.24, dampingFraction: 0.66), value: pressed)
            .contentShape(Capsule())
    }
}

struct ReadAlongChip: View {
    let title: String
    var icon = "checkmark.circle.fill"
    let selected: Bool
    let action: () -> Void
    @Environment(\.sproutTheme) private var theme

    var body: some View {
        Button {
            SproutFeedback.shared.play(.pop, theme: theme)
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: SproutTheme.Size.secondary)
                .foregroundStyle(selected ? SproutTheme.hex(0x28251C) : theme.ink)
                .background(selected ? theme.green : theme.card, in: Capsule())
                .overlay(Capsule().strokeBorder(theme.outline))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

enum SproutPose: String, CaseIterable {
    case wave, holdBook = "hold_book", listen, cheer, sleep, point
}

struct SproutMascot: View {
    let pose: SproutPose
    var size: CGFloat
    @ViewBuilder var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "mascot_xiaoya_\(pose.rawValue)", withExtension: "png", subdirectory: "ReadAlongMedia/Mascots"),
               let artwork = UIImage(contentsOfFile: url.path) {
                Image(uiImage: artwork).resizable().scaledToFit()
            } else {
                Image(systemName: pose == .sleep ? "moon.stars.fill" : "leaf.fill")
                    .resizable().scaledToFit().foregroundStyle(SproutTheme.day.green)
                    .padding(size * 0.18)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct SproutMessage: View {
    let text: String
    var pose: SproutPose = .listen
    var loading = false
    @Environment(\.sproutTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var floating = false

    var body: some View {
        VStack(spacing: 10) {
            SproutMascot(pose: pose, size: 100)
                .offset(y: floating ? -5 : 0)
                .task {
                    if loading && !reduceMotion {
                        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { floating = true }
                    }
                }
            Text(text).font(SproutTheme.bookTitle).multilineTextAlignment(.center)
        }
        .foregroundStyle(theme.ink)
        .frame(maxWidth: .infinity)
        .padding(20)
    }
}

struct SproutCard: ViewModifier {
    var radius = SproutTheme.Radius.section
    @Environment(\.sproutTheme) private var theme
    func body(content: Content) -> some View {
        content.background(theme.card, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(theme.outline))
            .shadow(color: theme.shadow, radius: 16, y: 4)
    }
}

@MainActor
final class SproutFeedback {
    static let shared = SproutFeedback()
    static let promptsKey = "readAlong.spokenPrompts"
    static let effectsKey = "readAlong.soundEffects"
    private let narrator = AVSpeechSynthesizer()
    private var effect: AVAudioPlayer?

    func say(_ label: String, locale: String = "zh-CN", theme: SproutTheme = .day, allowAtNight: Bool = false) {
        guard theme == .day || allowAtNight, !UIAccessibility.isVoiceOverRunning,
              UserDefaults.standard.object(forKey: Self.promptsKey) as? Bool ?? true else { return }
        let utterance = AVSpeechUtterance(string: label)
        utterance.voice = AVSpeechSynthesisVoice(language: locale)
        utterance.volume = theme == .day ? 0.25 : 0.15
        narrator.stopSpeaking(at: .immediate)
        narrator.speak(utterance)
    }

    func stopPrompt() { narrator.stopSpeaking(at: .immediate) }

    enum Sound: String { case pop, page, star }
    func play(_ sound: Sound, theme: SproutTheme = .day) {
        guard theme == .day, UserDefaults.standard.object(forKey: Self.effectsKey) as? Bool ?? true,
              let url = Bundle.main.url(forResource: "sprout_\(sound.rawValue)", withExtension: "wav", subdirectory: "ReadAlongMedia")
        else { return }
        effect = try? AVAudioPlayer(contentsOf: url)
        effect?.play()
    }
}
