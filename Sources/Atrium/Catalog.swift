import AppKit

/// 一款可安装的工具。清单随应用打包在 Resources/tools.json：
/// 新增工具只需在清单里加一项并发布新版本，用户更新 Atrium 后就能看到并安装。
struct Tool: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let tagline: String
    let summary: String
    let category: String
    /// GitHub 仓库，形如 owner/name。
    let repository: String
    let bundleIdentifier: String
    /// 安装后的应用名（不含 .app）。
    let appName: String
    /// Release 资源名前缀，用来挑选安装包。
    let assetPrefix: String
    let minimumSystem: String
    /// Resources/ToolIcons 下的 png 文件名（不含扩展名）。
    let icon: String?
    var appleSiliconOnly: Bool?
    var maximumSystemMajor: Int?

    var repositoryURL: URL { URL(string: "https://github.com/\(repository)")! }
    var releasesURL: URL { URL(string: "https://github.com/\(repository)/releases")! }

    private static let appleSilicon: Bool = {
        var available: Int32 = 0
        var size = MemoryLayout.size(ofValue: available)
        return sysctlbyname("hw.optional.arm64", &available, &size, nil, 0) == 0 && available == 1
    }()

    var compatibilityMessage: String? {
        compatibility(on: ProcessInfo.processInfo.operatingSystemVersion, appleSilicon: Self.appleSilicon)
    }

    func compatibility(on os: OperatingSystemVersion, appleSilicon: Bool) -> String? {
        if appleSiliconOnly == true && !appleSilicon { return "需要 Apple 芯片" }
        if let maximumSystemMajor, os.majorVersion > maximumSystemMajor { return "仅支持 macOS \(maximumSystemMajor)" }
        if let required = AppVersion(minimumSystem),
           AppVersion("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")! < required {
            return "需要 macOS \(minimumSystem)"
        }
        return nil
    }

    var isSupported: Bool { compatibilityMessage == nil }

    /// 先查安装目录，避免 LaunchServices 返回开发副本或过期的打包产物。
    var installedURL: URL? {
        let fm = FileManager.default
        var candidates = [URL(fileURLWithPath: "/Applications/\(appName).app"),
                          fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/\(appName).app")]
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            candidates.append(url)
        }
        return candidates.first { url in
            // 跳过回收站、构建目录里的副本，只认真正装好的应用
            let path = url.path
            guard fm.fileExists(atPath: path), !path.hasPrefix("/Volumes/"),
                  !url.pathComponents.contains(where: {
                      $0.hasPrefix(".") || $0.hasSuffix(".noindex") || $0 == "Build"
                  }) else { return false }
            return Self.bundleInfo(at: url)?["CFBundleIdentifier"] as? String == bundleIdentifier
        }
    }

    /// 同一路径下的应用更新后，直接读取磁盘上的 Info.plist，避免拿到 Bundle 缓存的旧版本。
    static func bundleInfo(at url: URL) -> [String: Any]? {
        let info = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: info) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    var bundledIcon: NSImage? {
        guard let icon, let url = Bundle.main.url(forResource: icon, withExtension: "png", subdirectory: "ToolIcons") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }

    var runningApplications: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
    }
}

enum Catalog {
    static func load() -> [Tool] {
        guard let url = Bundle.main.url(forResource: "tools", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let tools = try? JSONDecoder().decode([Tool].self, from: data) else { return [] }
        return tools
    }
}
