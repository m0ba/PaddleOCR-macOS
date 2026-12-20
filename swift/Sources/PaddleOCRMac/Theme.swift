import SwiftUI
import AppKit

extension Color {
    static let appAccent = Color(red: 0.08, green: 0.46, blue: 1.0)
    static let appIndigo = Color(red: 0.43, green: 0.32, blue: 0.96)
    static let appTeal = Color(red: 0.08, green: 0.70, blue: 0.65)
    static let appBackground = Color(nsColor: .windowBackgroundColor)
    static let appCard = Color(nsColor: .controlBackgroundColor)
    static let appLabel = Color(nsColor: .labelColor)
    static let appSecondary = Color(nsColor: .secondaryLabelColor)
    static let appSeparator = Color(nsColor: .separatorColor)
}

extension ShapeStyle where Self == Color {
    static var appAccent: Color { .appAccent }
    static var appSecondary: Color { .appSecondary }
}

struct AppBackground: View {
    var body: some View {
        ZStack {
            Color.appBackground
            RadialGradient(
                colors: [Color.appAccent.opacity(0.11), Color.clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 620
            )
            RadialGradient(
                colors: [Color.appIndigo.opacity(0.09), Color.clear],
                center: .bottomTrailing,
                startRadius: 40,
                endRadius: 680
            )
        }
        .ignoresSafeArea()
    }
}

struct CardModifier: ViewModifier {
    var radius: CGFloat = 14
    var padding: CGFloat = 10
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.appCard.opacity(0.90))
                    .shadow(color: .black.opacity(0.055), radius: 16, x: 0, y: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.8)
            )
    }
}

extension View {
    func cardStyle(radius: CGFloat = 14, padding: CGFloat = 10) -> some View {
        modifier(CardModifier(radius: radius, padding: padding))
    }
}

struct PressScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.975
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.snappy(duration: 0.14), value: configuration.isPressed)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var fullWidth: Bool = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, 13)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.appAccent, Color.appAccent.opacity(0.84)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: Color.appAccent.opacity(0.22), radius: 8, x: 0, y: 3)
            )
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.snappy(duration: 0.14), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var fullWidth: Bool = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.8, weight: .semibold))
            .foregroundStyle(Color.appLabel)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.appCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.appSeparator.opacity(0.75), lineWidth: 0.8)
                    )
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.snappy(duration: 0.14), value: configuration.isPressed)
    }
}

struct DestructiveButtonStyle: ButtonStyle {
    var fullWidth: Bool = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(red: 0.91, green: 0.20, blue: 0.24))
                    .shadow(color: Color.red.opacity(0.16), radius: 6, x: 0, y: 3)
            )
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.snappy(duration: 0.14), value: configuration.isPressed)
    }
}

struct IconTile: View {
    let systemName: String
    var size: CGFloat = 42
    var colors: [Color] = [.appAccent, .appIndigo]
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: colors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .shadow(color: (colors.first ?? .appAccent).opacity(0.22), radius: 8, x: 0, y: 4)
            Image(systemName: systemName)
                .font(.system(size: size * 0.43, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

struct StatusBadge: View {
    let text: String
    var color: Color = .appTeal
    var showsDot: Bool = true
    var body: some View {
        HStack(spacing: 5) {
            if showsDot {
                Circle().fill(color).frame(width: 6, height: 6)
            }
            Text(text)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(color.opacity(0.13)))
    }
}

struct ToastView: View {
    let message: String
    var body: some View {
        Text(message)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.appLabel)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule(style: .continuous))
            .overlay(Capsule(style: .continuous).strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.14), radius: 16, x: 0, y: 8)
    }
}

struct PageHeader: View {
    let title: String
    let subtitle: String
    var trailing: AnyView? = nil
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            if let trailing { trailing }
        }
    }
}

struct InfoRow: View {
    let icon: String
    let title: String
    let value: String
    var color: Color = .appAccent
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.appLabel)
            Spacer()
            Text(value)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.appSecondary)
                .textSelection(.enabled)
        }
    }
}
