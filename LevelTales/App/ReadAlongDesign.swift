import AVFoundation
import SwiftUI
import UIKit

enum SproutTheme: Equatable {
    case day, bedtime

    private var isNight: Bool { self == .bedtime }

    var background: Color { Self.hex(isNight ? 0x17253E : 0xFFFAEE) }
    var card: Color { Self.hex(isNight ? 0x253753 : 0xFFFFFF) }
    var ink: Color { Self.hex(isNight ? 0xFFF6DF : 0x203E39) }
    var secondary: Color { Self.hex(isNight ? 0xC1CFE4 : 0x526C65) }
    var outline: Color { Self.hex(isNight ? 0x405371 : 0xECE6D7) }
    var accent: Color { Self.hex(isNight ? 0xFFDB86 : 0x176B59) }
    var green: Color { Self.hex(isNight ? 0xFFDB86 : 0x99E4BA) }
    var greenEdge: Color { Self.hex(isNight ? 0xC69250 : 0x60BC91) }
    var lavender: Color { Self.hex(0xECE3FF) }
    var mint: Color { Self.hex(0xD7F5E4) }
    var orange: Color { !isNight ? Self.hex(0xFF9F2E) : green }
    var star: Color { !isNight ? Self.hex(0xFFC93C) : green }
    var chinese: Color { Self.hex(!isNight ? 0xFF7A59 : 0xD98A76) }
    var english: Color { Self.hex(!isNight ? 0x3FA7FF : 0x7FA8D9) }
    var ai: Color { Self.hex(!isNight ? 0x9B7EDE : 0x9180BA) }
    var cream: Color { !isNight ? Self.hex(0xFFEDCB) : card }
    var sky: Color { !isNight ? Self.hex(0xE8F6FF) : card }
    var shadow: Color { isNight ? .clear : Self.hex(0x714F20).opacity(0.08) }
    var homeAction: Color { Self.hex(isNight ? 0xFFDB86 : 0xFFDA76) }
    var secondarySurface: Color { Self.hex(isNight ? 0x304461 : 0xF2F1E5) }
    var selectionSurface: Color { isNight ? Self.hex(0x405371) : mint }
    var scheme: ColorScheme { !isNight ? .light : .dark }
    var bedtimeShelf: Color { !isNight ? Self.hex(0x46578A) : green }

    func color(for topic: ReadAlongTopic) -> Color {
        switch topic {
        case .bedtime: bedtimeShelf
        case .animals: orange
        case .habits: green
        case .adventure: english
        }
    }

    static let parentBackground = SproutTheme.day.background
    static let parentAccent = SproutTheme.day.accent

    enum Radius { static let section: CGFloat = 24; static let book: CGFloat = 16 }
    enum Size { static let primary: CGFloat = 64; static let secondary: CGFloat = 48 }
    static let heading = Font.system(.title2, design: .rounded, weight: .bold)
    static let bookTitle = Font.system(.headline, design: .rounded, weight: .bold)
    static let meta = Font.system(.footnote, design: .rounded, weight: .medium)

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

enum SproutTone { case green, orange, purple, honey }

struct ReadAlongJelly: ButtonStyle {
    var tone: SproutTone = .green
    var compact = false
    @Environment(\.sproutTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    private var fill: Color {
        switch tone { case .green: theme.green; case .orange: theme.orange; case .purple: theme.ai; case .honey: theme.homeAction }
    }

    private var edge: Color {
        switch tone {
        case .honey: SproutTheme.hex(0xECAA4D)
        case .green: theme.greenEdge
        default: fill.opacity(0.68)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return configuration.label
            .font(.system(compact ? .subheadline : .headline, design: .rounded, weight: .bold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, compact ? 10 : 16)
            .frame(minHeight: compact ? SproutTheme.Size.secondary - 4 : SproutTheme.Size.primary - 4)
            .foregroundStyle(SproutTheme.hex(0x28251C))
            .background(fill, in: Capsule())
            .offset(y: pressed ? 4 : 0)
            .padding(.bottom, 4)
            .background(edge, in: Capsule())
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
    case wave, holdBook = "hold_book", listen, cheer, sleep, point, paint, moon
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
            .shadow(color: theme.shadow, radius: 7, y: 4)
    }
}

@MainActor
final class SproutFeedback {
    static let shared = SproutFeedback()
    static let promptsKey = ProductScope.current.preferenceKey("readAlong.spokenPrompts")
    static let effectsKey = ProductScope.current.preferenceKey("readAlong.soundEffects")
    private let narrator = AVSpeechSynthesizer()
    private var effect: AVAudioPlayer?

    func say(_ label: String, locale: String = "zh-CN", theme: SproutTheme = .day, allowAtNight: Bool = false) {
        guard theme != .bedtime || allowAtNight, !UIAccessibility.isVoiceOverRunning,
              UserDefaults.standard.object(forKey: Self.promptsKey) as? Bool ?? true else { return }
        let utterance = AVSpeechUtterance(string: label)
        utterance.voice = AVSpeechSynthesisVoice(language: locale)
        utterance.volume = theme != .bedtime ? 0.25 : 0.15
        narrator.stopSpeaking(at: .immediate)
        narrator.speak(utterance)
    }

    func stopPrompt() { narrator.stopSpeaking(at: .immediate) }

    enum Sound: String { case pop, page, star }
    func play(_ sound: Sound, theme: SproutTheme = .day) {
        guard theme != .bedtime, UserDefaults.standard.object(forKey: Self.effectsKey) as? Bool ?? true,
              let url = Bundle.main.url(forResource: "sprout_\(sound.rawValue)", withExtension: "wav", subdirectory: "ReadAlongMedia")
        else { return }
        effect = try? AVAudioPlayer(contentsOf: url)
        effect?.play()
    }
}

/// Shared visual introduction for a home action and its destination.
struct StoryFeatureHeader: View {
    let action: StoryHomeAction
    let title: String
    let detail: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let story = action == .create
        return HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                SproutMascot(pose: story ? .paint : .moon, size: 68)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(SproutTheme.bookTitle)
                Text(detail).font(SproutTheme.meta)
            }
            .foregroundStyle(SproutTheme.hex(story ? 0x56388D : 0x155C4C))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(story ? SproutTheme.day.lavender : SproutTheme.day.mint,
                    in: RoundedRectangle(cornerRadius: SproutTheme.Radius.section))
    }
}

extension View {
    func storyFormStyle() -> some View {
        self.scrollContentBackground(.hidden)
            .background(SproutTheme.day.background.ignoresSafeArea())
            .tint(SproutTheme.day.accent)
            .fontDesign(.rounded)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(SproutTheme.day.background, for: .navigationBar)
            .environment(\.colorScheme, .light)
    }
}
