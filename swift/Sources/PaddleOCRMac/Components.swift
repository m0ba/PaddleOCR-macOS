import SwiftUI

struct PillSegmentedControl<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    withAnimation(.snappy(duration: 0.24)) { selection = option }
                } label: {
                    Text(label(option))
                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color.appLabel : Color.appSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background {
                            if selected {
                                Capsule(style: .continuous)
                                    .fill(Color.appCard)
                                    .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 1.5)
                                    .matchedGeometryEffect(id: "pill", in: namespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule(style: .continuous).fill(Color.appSeparator.opacity(0.18)))
    }
}

struct SourcePicker: View {
    @Binding var source: String
    var onChange: (String) -> Void
    var body: some View {
        PillSegmentedControl(
            options: ["cn", "global"],
            selection: Binding(get: { source }, set: { newValue in
                source = newValue
                onChange(newValue)
            }),
            label: { $0 == "cn" ? "国内源" : "海外源" }
        )
    }
}

struct ToggleCard: View {
    let icon: String
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.appAccent)
                .frame(width: 32, height: 32)
                .background(Color.appAccent.opacity(0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.appLabel)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.appSecondary)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.appAccent)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.appCard.opacity(0.72))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.appSeparator.opacity(0.45), lineWidth: 0.7)
                )
        )
    }
}

struct ProgressBarView: View {
    var fraction: Double? = nil
    var tint: Color = .appAccent
    var height: CGFloat = 8
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.appSeparator.opacity(0.22))
                if let fraction {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [tint, tint.opacity(0.7)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(height, geo.size.width * min(1, max(0, fraction))))
                        .animation(.snappy(duration: 0.28), value: fraction)
                } else {
                    Capsule()
                        .fill(Color.appAccent.opacity(0.28))
                        .frame(width: geo.size.width * 0.32)
                        .offset(x: 0)
                }
            }
        }
        .frame(height: height)
    }
}

struct ModelRow: View {
    let component: ModelComponent
    var busy: Bool = false
    var onDownload: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: 14) {
            IconTile(
                systemName: component.icon,
                size: 42,
                colors: colors(for: component.id)
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(component.displayTitle)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color.appLabel)
                Text(component.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 10)
            Text(component.sizeText)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Color.appSecondary)
            if component.installed {
                StatusBadge(text: "已安装", color: .appTeal)
                if let onDelete {
                    Button("删除", action: onDelete)
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(busy)
                }
            } else if let onDownload {
                Button("下载", action: onDownload)
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(busy)
            }
        }
        .padding(.vertical, 2)
    }

    private func colors(for id: String) -> [Color] {
        switch id {
        case "vlm", "vlm-1.8-4bit": return [.appAccent, .appIndigo]
        case "vlm-1.6-4bit": return [.orange, .appIndigo]
        case "layout", "layout-v3": return [.appTeal, .appAccent]
        case "postprocess": return [.orange, .pink]
        default: return [.appAccent, .appIndigo]
        }
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let subtitle: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Color.appAccent)
                .frame(width: 62, height: 62)
                .background(Color.appAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.appLabel)
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.appSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}
