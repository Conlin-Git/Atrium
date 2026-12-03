import AppKit
import Observation

/// 每款工具的本地安装状态与 GitHub 上的发布信息。
@MainActor
@Observable
final class ToolStore {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case working(String)
        case failed(String)
    }

    struct Remote {
        let latest: Release?
        let installer: Release.Asset?
        /// 所有版本所有安装包的累计下载次数。
        let totalDownloads: Int
    }

    let tools: [Tool]
    private(set) var installedVersions: [String: String] = [:]
    private(set) var installedURLs: [String: URL] = [:]
    private(set) var remotes: [String: Remote] = [:]
    private(set) var remoteErrors: [String: String] = [:]
    private(set) var phases: [String: Phase] = [:]
    private(set) var isRefreshing = false
    private(set) var lastRefreshed: Date?
    /// 这次启动才出现在清单里的工具（随 Atrium 新版本加入），卡片上标「新」。
    let newToolIDs: Set<String>

    init(tools: [Tool] = Catalog.load()) {
        self.tools = tools
        let seenKey = "AtriumSeenToolIDs"
        let ids = tools.map(\.id)
        if let seen = UserDefaults.standard.stringArray(forKey: seenKey) {
            newToolIDs = Set(ids).subtracting(seen)
            UserDefaults.standard.set(Array(Set(seen).union(ids)), forKey: seenKey)
        } else {
            // 第一次打开时所有工具都是初始清单，不标「新」
            newToolIDs = []
            UserDefaults.standard.set(ids, forKey: seenKey)
        }
        refreshLocal()
    }

    // MARK: - 状态

    func refreshLocal() {
        for tool in tools {
            if let url = tool.installedURL {
                installedURLs[tool.id] = url
                installedVersions[tool.id] = Bundle(url: url)?
                    .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            } else {
                installedURLs[tool.id] = nil
                installedVersions[tool.id] = nil
            }
        }
    }

    func refreshRemote() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await withTaskGroup(of: (String, Result<Remote, Error>).self) { group in
            for tool in tools {
                group.addTask {
                    do {
                        let releases = try await GitHub.releases(of: tool.repository)
                        let latest = GitHub.latestStable(releases)
                        let total = releases.flatMap(\.assets).reduce(0) { $0 + $1.downloadCount }
                        return (tool.id, .success(Remote(latest: latest, installer: latest?.installer(prefix: tool.assetPrefix),
                                                         totalDownloads: total)))
                    } catch {
                        return (tool.id, .failure(error))
                    }
                }
            }
            for await (id, result) in group {
                switch result {
                case .success(let remote):
                    remotes[id] = remote
                    remoteErrors[id] = nil
                case .failure(let error):
                    remoteErrors[id] = error.localizedDescription
                }
            }
        }
        lastRefreshed = Date()
    }

    func phase(of tool: Tool) -> Phase { phases[tool.id] ?? .idle }

    func isBusy(_ tool: Tool) -> Bool {
        switch phase(of: tool) {
        case .downloading, .working: true
        default: false
        }
    }

    var updatableTools: [Tool] { tools.filter { hasUpdate($0) } }

    func hasUpdate(_ tool: Tool) -> Bool {
        guard let installed = installedVersions[tool.id].flatMap(AppVersion.init),
              let latest = remotes[tool.id]?.latest?.version else { return false }
        return latest > installed
    }

    // MARK: - 操作

    func install(_ tool: Tool) {
        guard !isBusy(tool), let asset = remotes[tool.id]?.installer else { return }
        let updating = installedURLs[tool.id] != nil
        if updating, !tool.runningApplications.isEmpty {
            let alert = NSAlert()
            alert.messageText = "\(tool.name) 正在运行"
            alert.informativeText = "更新前会先退出 \(tool.name)，安装完成后自动重新打开。未保存的内容请先保存。"
            alert.addButton(withTitle: "退出并更新")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }

        phases[tool.id] = .downloading(0)
        Task {
            do {
                let url = try await Installer.install(tool, asset: asset) { fraction in
                    self.phases[tool.id] = .downloading(fraction)
                } stage: { message in
                    self.phases[tool.id] = .working(message)
                }
                phases[tool.id] = .idle
                refreshLocal()
                if installedURLs[tool.id] == nil { installedURLs[tool.id] = url }
                // 装完刷新一次，界面上的下载次数会把这次下载算进去
                await refreshRemote()
            } catch {
                phases[tool.id] = .failed(error.localizedDescription)
            }
        }
    }

    func updateAll() {
        updatableTools.forEach(install)
    }

    func open(_ tool: Tool) {
        guard let url = installedURLs[tool.id] else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func reveal(_ tool: Tool) {
        guard let url = installedURLs[tool.id] else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func dismissError(_ tool: Tool) {
        if case .failed = phase(of: tool) { phases[tool.id] = .idle }
    }
}
