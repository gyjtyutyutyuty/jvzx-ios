import SwiftUI

enum Theme {
    static let background = Color(red: 0.035, green: 0.035, blue: 0.045)
    static let surface = Color(red: 0.075, green: 0.075, blue: 0.09)
    static let surfaceHigh = Color(red: 0.11, green: 0.11, blue: 0.13)
    static let stroke = Color(red: 0.18, green: 0.18, blue: 0.22)
    static let neon = Color(red: 1.0, green: 0.14, blue: 0.28)
    static let neonSoft = Color(red: 1.0, green: 0.14, blue: 0.28).opacity(0.16)
    static let text = Color(white: 0.93)
    static let textDim = Color(white: 0.58)
    static let success = Color(red: 0.24, green: 0.86, blue: 0.52)
    static let warning = Color(red: 1.0, green: 0.72, blue: 0.24)

    static let mono = Font.system(size: 12, weight: .regular, design: .monospaced)
    static let monoSmall = Font.system(size: 11, weight: .regular, design: .monospaced)
}

struct NeonButtonStyle: ButtonStyle {
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundColor(prominent ? .black : Theme.text)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(prominent ? Theme.neon : Theme.surfaceHigh)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(prominent ? Color.clear : Theme.stroke, lineWidth: 1)
            )
            .shadow(color: prominent ? Theme.neon.opacity(0.45) : .clear, radius: 12, x: 0, y: 4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

struct Panel<Content: View>: View {
    var title: String?
    var subtitle: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(alignment: .firstTextBaseline) {
                    Text(title.uppercased())
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(Theme.textDim)
                        .tracking(1.2)
                    Spacer()
                    if let subtitle {
                        Text(subtitle)
                            .font(Theme.monoSmall)
                            .foregroundColor(Theme.textDim)
                    }
                }
            }
            content()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Theme.stroke, lineWidth: 1)
        )
    }
}

struct StatChip: View {
    let label: String
    let value: String
    var tint: Color = Theme.neon

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundColor(Theme.textDim)
                .tracking(0.8)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundColor(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.surfaceHigh)
        )
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 42, weight: .light))
                .foregroundColor(Theme.neon)
                .shadow(color: Theme.neon.opacity(0.6), radius: 16)
            Text(title)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundColor(Theme.text)
            Text(message)
                .font(.system(size: 13))
                .foregroundColor(Theme.textDim)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 320)
        .padding(28)
    }
}

extension View {
    func neonGlow(_ intensity: Double = 0.5) -> some View {
        shadow(color: Theme.neon.opacity(intensity), radius: 14, x: 0, y: 0)
    }

    func screenBackground() -> some View {
        self.background(Theme.background.ignoresSafeArea())
    }
}
