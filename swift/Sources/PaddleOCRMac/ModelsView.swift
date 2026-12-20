import SwiftUI
import AppKit
import Shared

struct ModelsView: View {
    @EnvironmentObject private var app: AppState
    @State private var pendingDelete: ModelComponent?
    @State private var showComponents = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                PageHeader(
                    title: "模型",
                    subtitle: "",
                    trailing: AnyView(
                        StatusBadge(
                            text: app.requiredModelsReady ? app.activeProfileName : "当前方案未下载",
                            color: app.requiredModelsReady ? .appTeal : .orange
                        )
                    )
                )

                sourceBar
                if app.isDownloading { DownloadProgressCard() }
                if let err = app.downloadError { ErrorBanner(message: err) }

                profilesSection
                componentsSection
                storageSection
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollIndicators(.hidden)
        .alert(item: $pendingDelete) { model in
            Alert(
                title: Text("删除 \(model.displayTitle)？"),
                message: Text("将删除 \(model.sizeText) 的本地文件；依赖它的模型方案需要重新下载后才能使用。"),
                primaryButton: .destructive(Text("删除")) {
                    app.deleteComponent(model.id)
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }

    private var sourceBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(systemName: "network")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.appTeal)
                    .frame(width: 24, height: 24)
                    .background(Color.appTeal.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text("下载源")
                    .font(.system(size: 11.6, weight: .semibold))
                    .foregroundStyle(Color.appLabel)
                Spacer(minLength: 4)
                SourcePicker(
                    source: Binding(get: { app.source }, set: { app.setSource($0) }),
                    onChange: { _ in }
                )
            }
            Text(app.source == "cn" ? "ModelScope + 百度 BOS · 国内推荐" : "Hugging Face · 海外网络")
                .font(.system(size: 9.4))
                .foregroundStyle(Color.appSecondary)
                .lineLimit(1)
                .padding(.leading, 31)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.appCard.opacity(0.90))
                .shadow(color: .black.opacity(0.035), radius: 7, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.8)
        )
    }

    private var profilesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("模型方案")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
            }
            VStack(spacing: 8) {
                ForEach(app.profiles) { profile in
                    ProfileCard(profile: profile)
                }
            }
            if app.profiles.isEmpty {
                EmptyStateView(
                    icon: "cube.transparent",
                    title: "正在读取模型目录…",
                    subtitle: "本地引擎就绪后会显示可用方案。"
                )
            }
        }
    }

    private var componentsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { showComponents.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.appIndigo)
                        .frame(width: 24, height: 24)
                        .background(Color.appIndigo.opacity(0.11), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    Text("已安装组件")
                        .font(.system(size: 11.8, weight: .semibold))
                        .foregroundStyle(Color.appLabel)
                    Text(app.installedComponents.isEmpty ? "暂无" : "\(app.installedComponents.count) 个 · \(AppPaths.humanBytes(app.usage.models))")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.appSecondary)
                    Spacer()
                    Image(systemName: showComponents ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.appSecondary)
                }
                .padding(.horizontal, 9)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.appCard.opacity(0.82))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.appSeparator.opacity(0.5), lineWidth: 0.8)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showComponents {
                VStack(spacing: 5) {
                    ForEach(app.installedComponents) { model in
                        CompactModelRow(component: model, busy: app.isDownloading || app.isProcessing) {
                            pendingDelete = model
                        }
                        if model.id != app.installedComponents.last?.id {
                            Divider().opacity(0.4)
                        }
                    }
                    if app.installedComponents.isEmpty {
                        Text("点击任一模型方案的“下载并使用”开始准备模型。")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.appSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8)
                .background(Color.appCard.opacity(0.58), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.appSeparator.opacity(0.45), lineWidth: 0.7))
            }
        }
    }

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.appTeal)
                    .frame(width: 25, height: 25)
                    .background(Color.appTeal.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("模型与缓存")
                        .font(.system(size: 11.8, weight: .semibold))
                        .foregroundStyle(Color.appLabel)
                    Text("模型 \(AppPaths.humanBytes(app.usage.models)) · 下载/缓存 \(AppPaths.humanBytes(app.usage.downloads + app.usage.paddlex + app.usage.hf + app.usage.modelscope + app.usage.cache + app.usage.temp + app.usage.logs)) · 输出 \(AppPaths.humanBytes(app.usage.outputs))")
                        .font(.system(size: 9.8))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
            }

            HStack(spacing: 6) {
                StorageActionButton(title: "清理缓存", icon: "sparkles") { app.clearTemp() }
                    .disabled(app.isDownloading || app.isProcessing || app.isClearingTemp)
                StorageActionButton(title: "未完成下载", icon: "trash") { app.deleteIncompleteDownloads() }
                    .disabled(app.isDownloading || app.isProcessing)
                StorageActionButton(title: "打开目录", icon: "folder") { app.openDataFolder() }
            }

            Text("数据目录：\(AppPaths.dataRoot.path) · 仅下载清单内受控文件并逐文件 SHA-256 校验，卸载时全部清除。")
                .font(.system(size: 9.3))
                .foregroundStyle(Color.appSecondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.appCard.opacity(0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.8)
        )
    }
}

// MARK: - Storage action

private struct StorageActionButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.8, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.appLabel)
            .frame(maxWidth: .infinity)
            .frame(height: 29)
            .background(Color.appCard, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.appSeparator.opacity(0.68), lineWidth: 0.7)
            )
        }
        .buttonStyle(PressScaleButtonStyle())
    }
}

// MARK: - Compact installed component row

private struct CompactModelRow: View {
    @EnvironmentObject private var app: AppState
    let component: ModelComponent
    let busy: Bool
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            IconTile(systemName: component.icon, size: 28, colors: [.appAccent, .appIndigo])
            VStack(alignment: .leading, spacing: 1) {
                Text(component.displayTitle)
                    .font(.system(size: 11.3, weight: .semibold))
                    .foregroundStyle(Color.appLabel)
                    .lineLimit(1)
                Text(component.subtitle)
                    .font(.system(size: 9.3))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(component.sizeText)
                .font(.system(size: 9.7, weight: .medium, design: .rounded))
                .foregroundStyle(Color.appSecondary)
                .lineLimit(1)
            StatusBadge(text: "已安装", color: .appTeal, showsDot: false)
            Button("删除") { onDelete() }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(busy)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Model profile card

private struct ProfileCard: View {
    @EnvironmentObject private var app: AppState
    let profile: ModelProfile

    private var isActive: Bool { app.activeProfileID == profile.id }
    private var isDownloadingThis: Bool { app.isDownloading && app.downloadProfileID == profile.id }
    private var busy: Bool { app.isDownloading || app.isProcessing }

    private var layoutShort: String {
        profile.layoutModelName.replacingOccurrences(of: "PP-DocLayout", with: "Layout")
    }

    private var icon: String {
        switch profile.id {
        case "vl-1.8-8bit": return "sparkles"
        case "vl-1.8-4bit": return "bolt.fill"
        default: return "clock.arrow.circlepath"
        }
    }

    private var colors: [Color] {
        switch profile.id {
        case "vl-1.8-8bit": return [.appAccent, .appIndigo]
        case "vl-1.8-4bit": return [.appTeal, .appAccent]
        default: return [.orange, .pink]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 7) {
                IconTile(systemName: icon, size: 30, colors: colors)
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.name)
                        .font(.system(size: 12.2, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    HStack(spacing: 5) {
                        Text(profile.badge)
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(isActive ? Color.white : Color.appAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(isActive ? Color.appAccent : Color.appAccent.opacity(0.11), in: Capsule(style: .continuous))
                        if profile.installed && !isActive {
                            Label("已安装", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Color.appTeal)
                        }
                        if profile.installed && isActive {
                            Label("当前使用", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Color.appAccent)
                        }
                    }
                }
                Spacer(minLength: 4)
                Text(profile.sizeText)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
            }

            Text(profile.note)
                .font(.system(size: 10))
                .foregroundStyle(Color.appSecondary)
                .lineSpacing(1.2)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 4) {
                metaChip("v\(profile.pipelineVersion.dropFirst())")
                metaChip(profile.quantization.replacingOccurrences(of: " MLX", with: ""))
                metaChip(layoutShort)
                metaChip("速度\(profile.speed)")
                metaChip("精度\(profile.accuracy)")
                Spacer(minLength: 0)
            }

            if isDownloadingThis {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(app.downloadMessage.isEmpty ? "正在下载…" : app.downloadMessage)
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int(app.downloadFraction * 100))%")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.appAccent)
                    }
                    ProgressBarView(fraction: app.downloadFraction, height: 5)
                }
            }

            actionButton
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isActive ? Color.appAccent.opacity(0.055) : Color.appCard.opacity(0.88))
                .shadow(color: .black.opacity(isActive ? 0.02 : 0.035), radius: 8, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isActive ? Color.appAccent.opacity(0.75) : Color.appSeparator.opacity(0.55), lineWidth: isActive ? 1.3 : 0.8)
        )
    }

    @ViewBuilder
    private var actionButton: some View {
        if isDownloadingThis {
            actionLabel("取消下载", icon: "xmark", filled: false) {
                app.cancelCurrentJob()
            }
            .disabled(false)
        } else if isActive && profile.installed {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                Text("当前使用")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(Color.appAccent)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(Color.appAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else if profile.installed {
            actionLabel("使用此方案", icon: "arrow.left.arrow.right", filled: false) {
                app.selectProfile(profile.id)
            }
            .disabled(busy)
        } else {
            actionLabel("下载并使用 · 需 \(profile.missingSizeText)", icon: "arrow.down.circle.fill", filled: true) {
                app.downloadProfile(profile)
            }
            .disabled(busy)
            .help("下载并使用 · 需 \(profile.missingSizeText)")
        }
    }

    private func actionLabel(_ title: String, icon: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.8, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(filled ? Color.white : Color.appLabel)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(filled ? Color.appAccent : Color.appCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(filled ? Color.clear : Color.appSeparator.opacity(0.7), lineWidth: 0.8)
            )
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    private func metaChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 8.8, weight: .medium, design: .rounded))
            .foregroundStyle(Color.appSecondary)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.appBackground.opacity(0.65), in: Capsule(style: .continuous))
    }
}

struct DownloadProgressCard: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(app.downloadMessage.isEmpty ? "正在下载模型…" : app.downloadMessage)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(Int(app.downloadFraction * 100))%")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appAccent)
                Button("取消下载") { app.cancelCurrentJob() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.appSecondary)
            }
            ProgressBarView(fraction: app.downloadFraction, height: 6)
            HStack(spacing: 6) {
                if !app.downloadFile.isEmpty {
                    Text(app.downloadFile)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if app.downloadTotal > 0 {
                    Text("\(AppPaths.humanBytes(app.downloadCompleted)) / \(AppPaths.humanBytes(app.downloadTotal))")
                        .font(.system(size: 9.5, design: .rounded))
                        .foregroundStyle(Color.appSecondary)
                }
            }
        }
        .padding(9)
        .background(Color.appCard.opacity(0.88), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.8))
    }
}
