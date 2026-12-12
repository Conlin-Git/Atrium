import AppKit
import Darwin

/// 下载并安装（或覆盖更新）一款工具。
/// 流程：从 Release 的 browser_download_url 下载 → 解压 zip / 挂载 dmg → 校验包标识与签名
/// → 原位替换已安装版本（没装过则放到 /Applications）→ 向系统登记。
enum Installer {
    // 首次安装和从临时签名升级时，也要核对工具自己的品牌证书。
    private static let certificates = [
        "com.conlin.Twig": "CA88B7D999CF00B4DEACB4625C224050D5114BA5",
        "com.conlin.MarkPeak": "20D8CBE83A71204EFEEC8D1BD1687EFA23B424BE",
        "local.snipgo.app": "B291F2C16ED2715FC7FEA91E056D6A1C147F6E2C"
    ]

    /// destination 为空时装到 destinationURL(for:) 决定的位置。
    static func install(_ tool: Tool, asset: Release.Asset, destination: URL? = nil,
                        progress: @escaping @MainActor (Double) -> Void,
                        stage: @escaping @MainActor (String) -> Void) async throws -> URL {
        let destination = destination ?? destinationURL(for: tool)
        _ = try hasInstalledApp(at: destination, bundleIdentifier: tool.bundleIdentifier)
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("Atrium-\(tool.id)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let archive = work.appendingPathComponent("download").appendingPathExtension(asset.browserDownloadUrl.pathExtension)
        try await Downloader.download(asset.browserDownloadUrl, to: archive, progress: progress)

        await stage("正在校验…")
        if certificates[tool.bundleIdentifier] != nil {
            try await UpdateSignature.verify(archive, from: asset.browserDownloadUrl)
        }
        let staged = try await Task.detached { try extractApp(from: archive, in: work, tool: tool) }.value

        // 允许从旧的临时签名迁移一次。已经使用新签名流程的工具须保持代码身份。
        if Tool.bundleInfo(at: destination)?["SUPublicEDKey"] as? String != nil {
            try UpdateSignature.verifyIdentity(of: staged, replacing: destination)
        }

        // 只有替换的正是正在运行的那一份时，才需要先退出它
        let running = await MainActor.run {
            tool.runningApplications.filter { $0.bundleURL?.standardizedFileURL == destination.standardizedFileURL }
        }
        if !running.isEmpty {
            await stage("正在退出 \(tool.name)…")
            try await terminate(running, name: tool.name)
        }

        await stage("正在安装…")
        try await Task.detached {
            try place(staged, at: destination, bundleIdentifier: tool.bundleIdentifier)
            try? run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                     ["-f", destination.path])
        }.value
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
        var arguments = ["--verify", "--deep", "--strict"]
        if let fingerprint = certificates[tool.bundleIdentifier] {
            arguments += ["-R=certificate leaf = H\"\(fingerprint)\""]
        }
        try run("/usr/bin/codesign", arguments + [app.path])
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

    static func place(_ staged: URL, at destination: URL, bundleIdentifier: String) throws {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".atrium-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let incoming = staging.appendingPathComponent(destination.lastPathComponent)
        try run("/usr/bin/ditto", [staged.path, incoming.path])
        try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", incoming.path])

        if try hasInstalledApp(at: destination, bundleIdentifier: bundleIdentifier) {
            let backup = parent.appendingPathComponent(".\(destination.lastPathComponent).atrium-old-\(UUID().uuidString)")
            try moveWithoutReplacing(destination, to: backup)
            do {
                // 核对实际移入备份的包，防止检查后目标路径被换成其他项目。
                guard (try? hasInstalledApp(at: backup, bundleIdentifier: bundleIdentifier)) == true else {
                    throw destinationConflict(destination)
                }
                try installWithoutReplacing(incoming, at: destination)
            } catch {
                do {
                    try moveWithoutReplacing(backup, to: destination)
                } catch {
                    throw AtriumError("无法恢复原应用。原件保留在 \(backup.path)，请检查目标位置后手动移回。")
                }
                throw error
            }
            try? fm.removeItem(at: backup)
        } else {
            try installWithoutReplacing(incoming, at: destination)
        }
    }

    private static func hasInstalledApp(at url: URL, bundleIdentifier: String) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            let code = errno
            if code == ENOENT { return false }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
        }
        guard info.st_mode & S_IFMT == S_IFDIR,
              Tool.bundleInfo(at: url)?["CFBundleIdentifier"] as? String == bundleIdentifier else {
            throw destinationConflict(url)
        }
        return true
    }

    private static func destinationConflict(_ url: URL) -> AtriumError {
        AtriumError("\(url.path) 已有同名项目。请将该项目移到其他位置后重试。")
    }

    private static func installWithoutReplacing(_ source: URL, at destination: URL) throws {
        do {
            try moveWithoutReplacing(source, to: destination)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            throw destinationConflict(destination)
        }
    }

    private static func moveWithoutReplacing(_ source: URL, to destination: URL) throws {
        if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
        }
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
    private let progress: AsyncStream<Int>.Continuation
    // URLSession 的串行 delegate 队列负责所有进度写入，成功写入文件后才发送 100%。
    private var lastPercent = 0
    private var continuation: CheckedContinuation<Void, Error>?
    private var movedError: Error?

    private init(destination: URL, progress: AsyncStream<Int>.Continuation) {
        self.destination = destination
        self.progress = progress
    }

    static func download(_ url: URL, to destination: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        let updates = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
        let reporting = Task { @MainActor in
            for await percent in updates.stream { progress(Double(percent) / 100) }
        }
        let result: Result<Void, Error>
        do {
            try await transfer(url, to: destination, progress: updates.continuation)
            result = .success(())
        } catch {
            result = .failure(error)
        }
        updates.continuation.finish()
        await reporting.value
        try result.get()
    }

    private static func transfer(_ url: URL, to destination: URL, progress: AsyncStream<Int>.Continuation) async throws {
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
        let percent = Int(min(fraction * 100, 99))
        guard percent > lastPercent else { return }
        lastPercent = percent
        progress.yield(percent)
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
            progress.yield(100)
            continuation?.resume()
        }
        continuation = nil
    }
}
