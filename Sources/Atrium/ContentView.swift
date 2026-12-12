import SwiftUI

struct ContentView: View {
    @Environment(ToolStore.self) private var store
    @Environment(Updater.self) private var updater

    private let columns = [GridItem(.adaptive(minimum: 280, maximum: 420), spacing: 18)]

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("全部工具")
                            .font(.headline)
                        Text("\(store.tools.count)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let date = store.lastRefreshed {
                            Text("更新于 \(date.formatted(date: .omitted, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(store.tools) { tool in
                            ToolCard(tool: tool)
                        }
                    }
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 22)
            }
            footer
        }
        .background(backdrop)
        .task { await store.refreshRemote() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refreshLocal()
        }
    }

    private var backdrop: some View {
        ZStack(alignment: .top) {
            Color(nsColor: .windowBackgroundColor)
            LinearGradient(colors: [Color.atriumGold.opacity(0.10), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 220)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
                .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text("Atrium")
                    .font(.system(size: 28, weight: .semibold, design: .serif))
                Text("精选 Mac 工具，一处安装，统一更新")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !store.updatableTools.isEmpty {
                Button {
                    store.updateAll()
                } label: {
                    Label("全部更新（\(store.updatableTools.count)）", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .tint(.atriumGold)
                .controlSize(.large)
            }
            Button {
                store.refreshLocal()
                Task { await store.refreshRemote() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(store.isRefreshing ? 360 : 0))
                    .animation(store.isRefreshing ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default,
                               value: store.isRefreshing)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .help("刷新（⌘R）")
            .disabled(store.isRefreshing)
        }
        .padding(.horizontal, 32)
        .padding(.top, 38)
        .padding(.bottom, 18)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("Atrium \(updater.currentVersion)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Text("·").foregroundStyle(.tertiary)
            Text("新工具随 Atrium 版本发布")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
            if let version = updater.availableVersion {
                Button("更新到 Atrium \(version)") { updater.offerAvailable() }
                    .buttonStyle(.borderedProminent)
                    .tint(.atriumGold)
                    .controlSize(.small)
            } else {
                Button(updater.checking ? "正在检查…" : "检查更新") {
                    Task { await updater.check(userInitiated: true) }
                }
                .buttonStyle(.link)
                .font(.caption)
                .disabled(updater.checking)
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

private struct ToolCard: View {
    let tool: Tool
    @Environment(ToolStore.self) private var store
    @State private var hovering = false

    private var installedVersion: String? { store.installedVersions[tool.id] }
    private var isInstalled: Bool { store.installedURLs[tool.id] != nil }
    private var remote: ToolStore.Remote? { store.remotes[tool.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                icon
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(tool.name)
                            .font(.title3.weight(.semibold))
                            .lineLimit(1)
                            .layoutPriority(1)
                        Text(tool.category)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .overlay(Capsule().strokeBorder(.quaternary))
                        if store.newToolIDs.contains(tool.id) {
                            Text("新")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.atriumGold, in: Capsule())
                                .foregroundStyle(.white)
                        }
                        if store.hasUpdate(tool) && tool.isSupported && !store.newToolIDs.contains(tool.id) {
                            Text("可更新")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.atriumGold.opacity(0.18), in: Capsule())
                                .foregroundStyle(Color.atriumGold)
                        }
                    }
                    Text(tool.tagline)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            Text(tool.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)
            Divider()
            footer
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 236, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(hovering ? 0.12 : 0.05), radius: hovering ? 14 : 6, y: hovering ? 6 : 2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07))
        }
        .scaleEffect(hovering ? 1.008 : 1)
        .animation(.easeOut(duration: 0.18), value: hovering)
        .onHover { hovering = $0 }
        .contextMenu { moreItems }
    }

    private var icon: some View {
        let image: NSImage
        if let url = store.installedURLs[tool.id] {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else if let bundled = tool.bundledIcon {
            image = bundled
        } else {
            image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
        }
        return Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: 60, height: 60)
    }

    @ViewBuilder
    private var footer: some View {
        switch store.phase(of: tool) {
        case .downloading(let fraction):
            progressRow(label: "正在下载 \(Int((fraction * 100).rounded()))%", value: fraction)
        case .working(let message):
            progressRow(label: message, value: nil)
        case .failed(let message):
            HStack(alignment: .center, spacing: 10) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .help(message)
                Spacer()
                Button("关闭") { store.dismissError(tool) }
                    .controlSize(.small)
                Button("重试") { store.install(tool) }
                    .controlSize(.small)
                    .disabled(!store.canInstall(tool))
            }
        case .idle:
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(versionLine)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.primary.opacity(0.8))
                    Text(metaLine)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .help(store.remoteErrors[tool.id] ?? "")
                }
                Spacer()
                primaryButton
                Menu {
                    moreItems
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    private func progressRow(label: String, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if let value {
                ProgressView(value: value).tint(.atriumGold)
            } else {
                ProgressView().progressViewStyle(.linear).tint(.atriumGold)
            }
        }
        .frame(minHeight: 30)
    }

    private var versionLine: String {
        let latest = remote?.latest?.version?.description
        switch (installedVersion, latest) {
        case let (installed?, latest?) where store.hasUpdate(tool):
            return "已安装 \(installed) → 最新 \(latest)"
        case let (installed?, _):
            return "已安装 \(installed)"
        case (nil, let latest?):
            return "最新版本 \(latest)"
        default:
            return isInstalled ? "已安装" : "未安装"
        }
    }

    private var metaLine: String {
        if let reason = tool.compatibilityMessage { return reason }
        if store.remoteErrors[tool.id] != nil, remote == nil { return "无法获取发布信息" }
        guard let remote else { return "正在获取发布信息…" }
        if remote.installer == nil { return "暂无可用安装包" }
        var parts = ["\(remote.totalDownloads.formatted()) 次下载"]
        if let size = remote.installer?.size {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var primaryButton: some View {
        let canDownload = store.canInstall(tool)
        if store.hasUpdate(tool) && canDownload {
            Button("更新") { store.install(tool) }
                .buttonStyle(.borderedProminent)
                .tint(.atriumGold)
                .disabled(!canDownload)
        } else if isInstalled {
            Button("打开") { store.open(tool) }
                .buttonStyle(.bordered)
        } else {
            Button("安装") { store.install(tool) }
                .buttonStyle(.borderedProminent)
                .tint(.atriumGold)
                .disabled(!canDownload)
                .help(tool.compatibilityMessage ?? "")
        }
    }

    @ViewBuilder
    private var moreItems: some View {
        if isInstalled {
            Button("打开 \(tool.name)") { store.open(tool) }
            Button("在访达中显示") { store.reveal(tool) }
            if !store.hasUpdate(tool), store.canInstall(tool) {
                Button("重新安装") { store.install(tool) }
            }
            Divider()
        }
        if let page = remote?.latest?.htmlUrl {
            Button("查看发布说明") { NSWorkspace.shared.open(page) }
        }
        Button("在 GitHub 上查看") { NSWorkspace.shared.open(tool.repositoryURL) }
    }
}

extension Color {
    /// 香槟金，与应用图标的拱门同色。
    static let atriumGold = Color(red: 0.72, green: 0.56, blue: 0.30)
}
