import SwiftUI

enum SproutColor: CaseIterable {
    case mint, sky, peach, lilac, sunshine

    var surface: Color {
        switch self {
        case .mint: Color(red: 0.79, green: 0.94, blue: 0.81)
        case .sky: Color(red: 0.80, green: 0.91, blue: 0.99)
        case .peach: Color(red: 1, green: 0.86, blue: 0.78)
        case .lilac: Color(red: 0.91, green: 0.86, blue: 0.99)
        case .sunshine: Color(red: 1, green: 0.93, blue: 0.69)
        }
    }

    var ink: Color {
        switch self {
        case .mint: Color(red: 0.12, green: 0.32, blue: 0.21)
        case .sky: Color(red: 0.12, green: 0.29, blue: 0.43)
        case .peach: Color(red: 0.41, green: 0.23, blue: 0.16)
        case .lilac: Color(red: 0.29, green: 0.21, blue: 0.47)
        case .sunshine: Color(red: 0.40, green: 0.29, blue: 0.10)
        }
    }
}

struct SproutButtonStyle: ButtonStyle {
    let color: SproutColor
    let wide: Bool
    let minimumHeight: CGFloat
    let selected: Bool

    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(color: SproutColor, wide: Bool = false, minimumHeight: CGFloat = 52, selected: Bool = false) {
        self.color = color
        self.wide = wide
        self.minimumHeight = minimumHeight
        self.selected = selected
    }

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: 20)
        configuration.label
            .font(.system(.headline, design: .rounded, weight: .semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minWidth: 48, maxWidth: wide ? .infinity : nil, minHeight: minimumHeight)
            .foregroundStyle(color.ink)
            .background {
                ZStack {
                    shape.fill(color.ink.opacity(0.42)).offset(y: pressed ? 1 : 4)
                    shape.fill(color.surface)
                        .overlay {
                            shape.strokeBorder(color.ink.opacity(selected ? 0.95 : 0.24), lineWidth: selected ? 2 : 1)
                        }
                }
            }
            .contentShape(shape)
            .opacity(enabled || selected ? 1 : 0.55)
            .offset(y: pressed && !reduceMotion ? 2 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: pressed)
    }
}

struct SproutTileLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .frame(width: 40, height: 40)
                .background(.white.opacity(0.60), in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: "arrow.right")
                .font(.subheadline.weight(.bold))
                .accessibilityHidden(true)
        }
    }
}
