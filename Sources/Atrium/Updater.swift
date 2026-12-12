import AppKit
import Observation

/// Atrium 自身的检查更新：启动时每天自动检查一次，菜单与窗口底部可手动检查。
/// 新版本的 Atrium 会带上新的工具清单，所以「更新 Atrium」也就是「获取新工具」。
/// 安装时下载 Atrium-<版本>.zip，校验包标识、版本与签名后，退出并原位替换、重新打开。
@MainActor
@Observable
final class Updater {
    static let shared = Updater()

    private let lastCheckKey = "AtriumLastUpdateCheck"
    private let skippedKey = "AtriumSkippedVersion"
    private(set) var checking = false
    /// 发现的新版本号，用于窗口底部提示。
    private(set) var availableVersion: String?
    private var availableRelease: Release?

    var repository: String {
        Bundle.main.object(forInfoDictionaryKey: "AtriumUpdateRepository") as? String ?? "Conlin-Git/Atrium"
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func checkOnLaunchIfNeeded() {
        let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 24 * 3600 else { return }
        Task { await check(userInitiated: false) }
    }

    func check(userInitiated: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            let release = try await GitHub.latestStable(GitHub.releases(of: repository))
            UserDefaults.standard.set(Date(), forKey: lastCheckKey)
            guard let release, let latest = release.version, let current = AppVersion(currentVersion), latest > current else {
                availableVersion = nil
                if userInitiated { alert("已是最新版本", "Atrium \(currentVersion) 是目前的最新版本。") }
                return
            }
            let version = latest.description
            availableVersion = version
            availableRelease = release
            if !userInitiated, UserDefaults.standard.string(forKey: skippedKey) == version { return }
            offer(release, version: version)
        } catch {
            if userInitiated { alert("无法检查更新", error.localizedDescription) }
        }
    }

    /// 窗口底部「更新到 x」按钮：直接弹出安装确认。
    func offerAvailable() {
        guard let release = availableRelease, let version = availableVersion else { return }
        offer(release, version: version)
    }

    private func offer(_ release: Release, version: String) {
        let alert = NSAlert()
        alert.messageText = "Atrium \(version) 已发布"
        var notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if notes.count > 1200 { notes = String(notes.prefix(1200)) + "…" }
        alert.informativeText = "当前版本 \(currentVersion)。更新后可获得新收录的工具。" + (notes.isEmpty ? "" : "\n\n" + notes)
        let archive = release.installer(prefix: "Atrium")
        let installable = archive?.name.lowercased().hasSuffix(".zip") == true
        alert.addButton(withTitle: installable ? "安装并重新打开" : "查看发布页")
        alert.addButton(withTitle: "以后再说")
        alert.addButton(withTitle: "跳过此版本")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if installable, let archive {
                Task { await install(archive.browserDownloadUrl, version: version, page: release.htmlUrl) }
            } else {
                NSWorkspace.shared.open(release.htmlUrl)
            }
        case .alertThirdButtonReturn:
            UserDefaults.standard.set(version, forKey: skippedKey)
        default:
            break
        }
    }

    // MARK: - 安装

    private func install(_ archive: URL, version: String, page: URL) async {
        let progress = ProgressPanel(title: "正在下载 Atrium \(version)…")
        progress.show()
        do {
            let newApp = try await download(archive, expectedVersion: version, progress: progress)
            progress.close()
            try relaunch(replacingWith: newApp)
        } catch {
            progress.close()
            let alert = NSAlert()
            alert.messageText = "更新失败"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "打开发布页")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(page) }
        }
    }

    /// 下载并解压，校验包标识、版本与签名完整性，返回解压出的 Atrium.app。
    private func download(_ url: URL, expectedVersion: String, progress panel: ProgressPanel) async throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("AtriumUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appendingPathComponent("Atrium.zip")
        try await Downloader.download(url, to: zip) { panel.update($0) }
        try await UpdateSignature.verify(zip, from: url)
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try Installer.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
        guard let app = try FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }),
              let bundle = Bundle(url: app) else { throw AtriumError("下载的安装包里没有 Atrium.app。") }
        guard bundle.bundleIdentifier == Bundle.main.bundleIdentifier else { throw AtriumError("下载的应用不是 Atrium。") }
        let downloaded = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        guard downloaded == expectedVersion else { throw AtriumError("安装包版本与发布版本不一致。") }
        guard let new = AppVersion(downloaded), let old = AppVersion(currentVersion), new > old else {
            throw AtriumError("下载的版本（\(downloaded)）不比当前版本 \(currentVersion) 新。")
        }
        try Installer.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        try UpdateSignature.verifyIdentity(of: app)
        return app
    }

    /// 退出后由脚本原位替换应用并重新打开；替换失败时恢复旧版本。
    private func relaunch(replacingWith newApp: URL) throws {
        let target = Bundle.main.bundleURL
        let parent = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw AtriumError("没有权限替换 \(target.path)。")
        }
        func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let backup = target.path + ".old"
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        let script = """
        while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
        rm -rf \(quote(backup))
        if mv \(quote(target.path)) \(quote(backup)) && mv \(quote(newApp.path)) \(quote(target.path)); then
            rm -rf \(quote(backup))
        else
            [ -d \(quote(backup)) ] && [ ! -d \(quote(target.path)) ] && mv \(quote(backup)) \(quote(target.path))
        fi
        xattr -dr com.apple.quarantine \(quote(target.path)) 2>/dev/null
        \(lsregister) -f \(quote(target.path))
        open \(quote(target.path))
        rm -rf \(quote(newApp.deletingLastPathComponent().deletingLastPathComponent().path))
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script]
        try process.run()
        NSApp.terminate(nil)
    }

    private func alert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }
}

/// 自更新下载期间的小进度面板。
@MainActor
private final class ProgressPanel {
    private let panel: NSPanel
    private let indicator = NSProgressIndicator()

    init(title: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 90),
                        styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "软件更新"
        let label = NSTextField(labelWithString: title)
        indicator.style = .bar
        indicator.isIndeterminate = false
        indicator.minValue = 0
        indicator.maxValue = 1
        let stack = NSStackView(views: [label, indicator])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        indicator.widthAnchor.constraint(equalToConstant: 280).isActive = true
        panel.contentView = stack
        panel.center()
    }

    func update(_ fraction: Double) { indicator.doubleValue = fraction }
    func show() { panel.makeKeyAndOrderFront(nil) }
    func close() { panel.close() }
}
