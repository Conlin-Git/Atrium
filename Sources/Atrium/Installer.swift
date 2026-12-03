import AppKit

/// 下载并安装（或覆盖更新）一款工具。
/// 流程：从 Release 的 browser_download_url 下载 → 解压 zip / 挂载 dmg → 校验包标识与签名
/// → 原位替换已安装版本（没装过则放到 /Applications）→ 向系统登记。
enum Installer {
    /// destination 为空时装到 destinationURL(for:) 决定的位置。
    static func install(_ tool: Tool, asset: Release.Asset, destination: URL? = nil,
                        progress: @escaping @MainActor (Double) -> Void,
                        stage: @escaping @MainActor (String) -> Void) async throws -> URL {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("Atrium-\(tool.id)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let archive = work.appendingPathComponent(asset.name)
        try await Downloader.download(asset.browserDownloadUrl, to: archive, progress: progress)

        await stage("正在校验…")
        let staged = try await Task.detached { try extractApp(from: archive, in: work, tool: tool) }.value

        let destination = destination ?? destinationURL(for: tool)
        // 只有替换的正是正在运行的那一份时，才需要先退出它
        let running = await MainActor.run {
            tool.runningApplications.filter { $0.bundleURL?.standardizedFileURL == destination.standardizedFileURL }
        }
        if !running.isEmpty {
            await stage("正在退出 \(tool.name)…")
            try await terminate(running, name: tool.name)
        }

        await stage("正在安装…")
        try await Task.detached { try place(staged, at: destination) }.value
        if !running.isEmpty {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try? await NSWorkspace.shared.openApplication(at: destination, configuration: configuration)
        }
        return destination
    }

    /// 已安装就原位覆盖；否则装到 /Applications，没有写权限时退到 ~/Applications。
    static func destinationURL(for tool: Tool) -> URL {
        let fm = FileManager.default
        if let installed = tool.installedURL, fm.isWritableFile(atPath: installed.deletingLastPathComponent().path) {
            return installed
        }
        if fm.isWritableFile(atPath: "/Applications") {
            return URL(fileURLWithPath: "/Applications/\(tool.appName).app")
        }
        let personal = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        try? fm.createDirectory(at: personal, withIntermediateDirectories: true)
        return personal.appendingPathComponent("\(tool.appName).app")
    }

    // MARK: - 解压与校验

    private static func extractApp(from archive: URL, in work: URL, tool: Tool) throws -> URL {
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)

        switch archive.pathExtension.lowercased() {
        case "zip":
            try run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path])
        case "dmg":
            let mount = work.appendingPathComponent("mount", isDirectory: true)
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            try run("/usr/bin/hdiutil", ["attach", archive.path, "-nobrowse", "-noautoopen", "-readonly",
                                         "-mountpoint", mount.path])
            defer { try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
            guard let app = findApp(in: mount, bundleIdentifier: tool.bundleIdentifier) else {
                throw AtriumError("安装包里没有找到 \(tool.name).app。")
            }
            try run("/usr/bin/ditto", [app.path, unpacked.appendingPathComponent(app.lastPathComponent).path])
        default:
            throw AtriumError("不支持的安装包格式：\(archive.lastPathComponent)")
        }

        guard let app = findApp(in: unpacked, bundleIdentifier: tool.bundleIdentifier) else {
            throw AtriumError("下载的安装包里没有 \(tool.name)（包标识 \(tool.bundleIdentifier)）。")
        }
        try run("/usr/bin/codesign", ["--verify", "--deep", app.path])
        // 统一命名，避免安装包里的应用名与清单不一致时装出两份
        let named = unpacked.appendingPathComponent("\(tool.appName).app")
        if app != named { try FileManager.default.moveItem(at: app, to: named) }
        return named
    }

    private static func findApp(in directory: URL, bundleIdentifier: String) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.pathExtension == "app" && Bundle(url: $0)?.bundleIdentifier == bundleIdentifier }
    }

    // MARK: - 替换

    private static func place(_ staged: URL, at destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            // 先把旧版移到同目录的临时名，新版就位后再删除；失败时还原
            let backup = destination.deletingLastPathComponent()
                .appendingPathComponent(".\(destination.lastPathComponent).atrium-old")
            try? fm.removeItem(at: backup)
            try fm.moveItem(at: destination, to: backup)
            do {
                try run("/usr/bin/ditto", [staged.path, destination.path])
            } catch {
                try? fm.removeItem(at: destination)
                try? fm.moveItem(at: backup, to: destination)
                throw error
            }
            try? fm.removeItem(at: backup)
        } else {
            try run("/usr/bin/ditto", [staged.path, destination.path])
        }
        try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", destination.path])
        try? run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                 ["-f", destination.path])
    }

    @MainActor
    private static func terminate(_ apps: [NSRunningApplication], name: String) async throws {
        apps.forEach { $0.terminate() }
        for _ in 0..<50 {
            if apps.allSatisfy(\.isTerminated) { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw AtriumError("\(name) 没有退出，请手动退出后重试。")
    }

    static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw AtriumError("\((tool as NSString).lastPathComponent) 执行失败（退出码 \(process.terminationStatus)）"
                              + (detail.isEmpty ? "。" : "：\(detail)"))
        }
    }
}

/// 带进度回调的下载。
final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @MainActor (Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var movedError: Error?

    private init(destination: URL, progress: @escaping @MainActor (Double) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    static func download(_ url: URL, to destination: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        let delegate = Downloader(destination: destination, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue(GitHub.userAgent, forHTTPHeaderField: "User-Agent")
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                session.downloadTask(with: request).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        let progress = self.progress
        Task { @MainActor in progress(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            movedError = AtriumError("下载失败（HTTP \(status)）。")
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            movedError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error ?? movedError {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}
