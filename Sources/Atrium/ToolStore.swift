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

    private let installedURL: (Tool) -> URL?
    private let releases: @Sendable (String) async throws -> [Release]
    @ObservationIgnored private var pendingRepositories: Set<String> = []
    @ObservationIgnored private var refreshingRepositories: Set<String> = []
    @ObservationIgnored private var dirtyRepositories: Set<String> = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var installRefreshTask: Task<Void, Never>?

    init(tools: [Tool] = Catalog.load(), installedURL: @escaping (Tool) -> URL? = { $0.installedURL },
         releases: @escaping @Sendable (String) async throws -> [Release] = { try await GitHub.releases(of: $0) }) {
        self.tools = tools
        self.installedURL = installedURL
        self.releases = releases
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
            setInstalledURL(installedURL(tool), for: tool)
        }
    }

    private func setInstalledURL(_ url: URL?, for tool: Tool) {
        installedURLs[tool.id] = url
        installedVersions[tool.id] = url.flatMap {
            Tool.bundleInfo(at: $0)?["CFBundleShortVersionString"] as? String
        }
    }

    func refreshRemote() async {
        let repositories = Set(tools.map(\.repository)).subtracting(refreshingRepositories)
        dirtyRepositories.subtract(repositories)
        await enqueueRemoteRefresh(repositories)?.value
    }

    // 批量安装的完成时间可能很接近，共用一个短窗口收集需要刷新的仓库。
    func refreshAfterInstall(_ tool: Tool) {
        dirtyRepositories.insert(tool.repository)
        guard installRefreshTask == nil else { return }
        installRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            let repositories = dirtyRepositories
            dirtyRepositories.removeAll()
            installRefreshTask = nil
            enqueueRemoteRefresh(repositories)
        }
    }

    @discardableResult
    private func enqueueRemoteRefresh(_ repositories: Set<String>) -> Task<Void, Never>? {
        pendingRepositories.formUnion(repositories)
        if refreshTask == nil, !pendingRepositories.isEmpty {
            isRefreshing = true
            refreshTask = Task { await refreshPendingRepositories() }
        }
        return refreshTask
    }

    private func refreshPendingRepositories() async {
        let toolsByRepository = Dictionary(grouping: tools, by: \.repository)
        while !pendingRepositories.isEmpty {
            refreshingRepositories = pendingRepositories
            pendingRepositories.removeAll()
            typealias Summary = (latest: Release?, downloads: Int)
            await withTaskGroup(of: (String, Result<Summary, Error>).self) { group in
                for repository in refreshingRepositories {
                    group.addTask { [releases] in
                        do {
                            let versions = try await releases(repository)
                            let downloads = versions.reduce(0) { total, release in
                                release.assets.reduce(total) { $0 + $1.downloadCount }
                            }
                            return (repository, .success((GitHub.latestStable(versions), downloads)))
                        } catch {
                            return (repository, .failure(error))
                        }
                    }
                }
                for await (repository, result) in group {
                    refreshingRepositories.remove(repository)
                    for tool in toolsByRepository[repository] ?? [] {
                        switch result {
                        case .success(let summary):
                            remotes[tool.id] = Remote(latest: summary.latest,
                                                      installer: summary.latest?.installer(prefix: tool.assetPrefix),
                                                      totalDownloads: summary.downloads)
                            remoteErrors[tool.id] = nil
                        case .failure(let error):
                            remoteErrors[tool.id] = error.localizedDescription
                        }
                    }
                }
            }
        }
        lastRefreshed = Date()
        refreshTask = nil
        isRefreshing = false
    }

    func phase(of tool: Tool) -> Phase { phases[tool.id] ?? .idle }

    func isBusy(_ tool: Tool) -> Bool {
        switch phase(of: tool) {
        case .downloading, .working: true
        default: false
        }
    }

    var updatableTools: [Tool] { tools.filter { hasUpdate($0) && canInstall($0) } }

    func canInstall(_ tool: Tool) -> Bool {
        installableAsset(for: tool) != nil
    }

    private func installableAsset(for tool: Tool) -> Release.Asset? {
        guard tool.isSupported, !isBusy(tool) else { return nil }
        return remotes[tool.id]?.installer
    }

    func hasUpdate(_ tool: Tool) -> Bool {
        guard let installed = installedVersions[tool.id].flatMap(AppVersion.init),
              let latest = remotes[tool.id]?.latest?.version else { return false }
        return latest > installed
    }

    // MARK: - 操作

    func install(_ tool: Tool) {
        guard let asset = installableAsset(for: tool) else { return }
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
                setInstalledURL(url, for: tool)
                refreshAfterInstall(tool)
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
