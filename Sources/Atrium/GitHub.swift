import Foundation

/// GitHub Releases 的读取。安装包一律通过 Release 资源的 browser_download_url 下载，
/// GitHub 会把这类下载计入该资源的 download_count，在仓库的 Release 页面和 API 里都能看到。
enum GitHub {
    static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return "Atrium/\(version)"
    }

    /// 跟随 GitHub 的分页链接，统计仓库的全部 Release。
    static func releases(of repository: String, session: URLSession = .shared,
                         api: URL = URL(string: "https://api.github.com")!) async throws -> [Release] {
        guard let firstPage = URL(string: "/repos/\(repository)/releases?per_page=100", relativeTo: api)?.absoluteURL else {
            throw AtriumError("仓库地址无效：\(repository)")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        var releases: [Release] = []
        var visited: Set<URL> = []
        var next: URL? = firstPage

        while let url = next {
            guard visited.insert(url).inserted else { throw AtriumError("GitHub 返回了重复的分页地址。") }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            if let response = response as? HTTPURLResponse, response.statusCode == 200 {
                releases += try decoder.decode([Release].self, from: data)
                next = try nextPage(response)
            } else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                switch status {
                case 404: throw AtriumError("找不到仓库 \(repository)。")
                case 403, 429: throw AtriumError("GitHub 请求过于频繁，请稍后再试。")
                default: throw AtriumError("GitHub 返回 HTTP \(status)。")
                }
            }
        }
        return releases
    }

    private static func nextPage(_ response: HTTPURLResponse) throws -> URL? {
        guard let current = response.url, let link = response.value(forHTTPHeaderField: "Link") else { return nil }
        for entry in link.split(separator: ",") {
            let parts = entry.split(separator: ">", maxSplits: 1)
            guard parts.count == 2, parts[1].split(separator: ";").contains(where: {
                let parameter = $0.trimmingCharacters(in: .whitespaces)
                return parameter == #"rel="next""# || parameter == "rel=next"
            }) else { continue }
            let address = parts[0].trimmingCharacters(in: .whitespaces)
            guard address.hasPrefix("<"),
                  let next = URL(string: String(address.dropFirst()), relativeTo: current)?.absoluteURL,
                  next.scheme == current.scheme, next.host == current.host, next.port == current.port else {
                throw AtriumError("GitHub 返回了无效的分页地址。")
            }
            return next
        }
        return nil
    }

    /// 最新的正式版本（排除草稿和预发布，按版本号取最大）。
    static func latestStable(_ releases: [Release]) -> Release? {
        releases
            .filter { !$0.draft && !$0.prerelease && $0.version != nil }
            .max { $0.version! < $1.version! }
    }
}

struct Release: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let size: Int
        let downloadCount: Int
        let browserDownloadUrl: URL
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlUrl: URL
    let draft: Bool
    let prerelease: Bool
    let publishedAt: Date?
    let assets: [Asset]

    var version: AppVersion? { AppVersion(tagName) }

    func installer(for tool: Tool) -> Asset? {
        guard let source = Installer.SparkleSource(rawValue: tool.bundleIdentifier) else {
            return installer(prefix: tool.assetPrefix)
        }
        guard let version, tagName == "v\(version)",
              let zip = assets.first(where: { $0.name == "\(tool.assetPrefix)-\(version).zip" }),
              let feed = try? source.appcastURL(for: tool, asset: zip),
              assets.contains(where: { $0.name == "appcast.xml" && $0.browserDownloadUrl == feed }) else {
            return nil
        }
        return zip
    }

    /// 应用安装包：名称以 prefix 开头的 .zip 优先，其次 .dmg。
    func installer(prefix: String) -> Asset? {
        let candidates = assets.filter {
            let name = $0.name.lowercased()
            return name.hasPrefix(prefix.lowercased()) && !name.hasPrefix(prefix.lowercased() + "-updates-")
                && !name.contains(".dsym.") && !name.hasSuffix("-symbols.zip")
        }
        if let version, let exact = candidates.first(where: { $0.name == "\(prefix)-\(version).zip" }) {
            return exact
        }
        return candidates.first { $0.name.lowercased().hasSuffix(".zip") }
            ?? candidates.first { $0.name.lowercased().hasSuffix(".dmg") }
    }
}

/// 点分版本号，如 1.2.10；可带 v 前缀。
struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    let components: [Int]

    init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        components = parts.map { $0! }
    }

    var description: String { components.map(String.init).joined(separator: ".") }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let a = index < lhs.components.count ? lhs.components[index] : 0
            let b = index < rhs.components.count ? rhs.components[index] : 0
            if a != b { return a < b }
        }
        return false
    }

    static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
}

struct AtriumError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
