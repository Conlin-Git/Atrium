import Foundation
import XCTest
@testable import Atrium

final class InstallerTests: XCTestCase {
    func testConflictingBundleIsPreservedByteForByte() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("Fixture.app")
        let staged = directory.appendingPathComponent("New.app")
        try makeBundle(at: destination, id: "com.example.other", version: "1.0.0")
        try makeBundle(at: staged, id: "com.example.fixture", version: "2.0.0")
        let files = ["Contents/Info.plist", "Contents/payload"]
        let original = try files.map { try Data(contentsOf: destination.appendingPathComponent($0)) }

        XCTAssertThrowsError(try Installer.place(staged, at: destination, bundleIdentifier: "com.example.fixture")) {
            XCTAssertTrue($0.localizedDescription.contains("同名项目"))
        }

        XCTAssertEqual(try files.map { try Data(contentsOf: destination.appendingPathComponent($0)) }, original)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)), ["Fixture.app", "New.app"])
    }

    func testDanglingSymlinkIsPreserved() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("Fixture.app")
        let staged = directory.appendingPathComponent("New.app")
        let absent = directory.appendingPathComponent("Absent.app")
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: absent)
        try makeBundle(at: staged, id: "com.example.fixture", version: "2.0.0")

        XCTAssertThrowsError(try Installer.place(staged, at: destination, bundleIdentifier: "com.example.fixture"))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: destination.path), absent.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))
    }

    func testFreshInstallAndSameBundleUpdate() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("Fixture.app")
        let first = directory.appendingPathComponent("First.app")
        let second = directory.appendingPathComponent("Second.app")
        try makeBundle(at: first, id: "com.example.fixture", version: "1.0.0")
        try makeBundle(at: second, id: "com.example.fixture", version: "2.0.0")

        try Installer.place(first, at: destination, bundleIdentifier: "com.example.fixture")
        XCTAssertEqual(Tool.bundleInfo(at: destination)?["CFBundleShortVersionString"] as? String, "1.0.0")
        try Installer.place(second, at: destination, bundleIdentifier: "com.example.fixture")
        XCTAssertEqual(Tool.bundleInfo(at: destination)?["CFBundleShortVersionString"] as? String, "2.0.0")
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)),
                       ["Fixture.app", "First.app", "Second.app"])
    }
}

final class ToolStoreTests: XCTestCase {
    @MainActor
    func testUnsupportedUpdateIsExcludedAndBothEntryPointsRefuseIt() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let application = directory.appendingPathComponent("Fixture.app")
        let minimum = "\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion + 1).0"
        let unsupported = tool("unsupported", minimum: minimum)
        let supported = tool("supported")
        try makeBundle(at: application, id: unsupported.bundleIdentifier, version: "1.0.0")
        let store = ToolStore(tools: [unsupported, supported], installedURL: { _ in application }, releases: { _ in
            [fixtureRelease]
        })
        await store.refreshRemote()

        XCTAssertTrue(store.hasUpdate(unsupported))
        XCTAssertFalse(store.canInstall(unsupported))
        XCTAssertEqual(store.updatableTools.map(\.id), [supported.id])
        store.install(unsupported)
        XCTAssertEqual(store.phase(of: unsupported), .idle)
        // 批量验证只使用不兼容样本，防止回归时真的去下载或改写应用。
        let batchStore = ToolStore(tools: [unsupported], installedURL: { _ in application }, releases: { _ in
            [fixtureRelease]
        })
        await batchStore.refreshRemote()
        batchStore.updateAll()
        XCTAssertEqual(batchStore.phase(of: unsupported), .idle)
        XCTAssertEqual(batchStore.installedVersions[unsupported.id], "1.0.0")
    }

    @MainActor
    func testDownloadTotalsIncludeThe101stRelease() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReleasePages.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let api = try XCTUnwrap(URL(string: "https://pagination.example"))
        let fixture = tool("paginated")
        let store = ToolStore(tools: [fixture], installedURL: { _ in nil }, releases: {
            try await GitHub.releases(of: $0, session: session, api: api)
        })
        await store.refreshRemote()

        XCTAssertNil(store.remoteErrors[fixture.id])
        XCTAssertEqual(store.remotes[fixture.id]?.totalDownloads, 101)
        XCTAssertEqual(store.remotes[fixture.id]?.latest?.version, AppVersion("101.0.0"))
        XCTAssertEqual(store.remotes[fixture.id]?.installer?.name, "Fixture.zip")
    }

    @MainActor
    func testInstallRefreshCoalescesRepositoriesAndManualRefreshFetchesAll() async throws {
        let tools = ["first", "second", "third"].map { tool($0) }
        let probe = ReleaseRequests()
        let store = ToolStore(tools: tools, installedURL: { _ in nil }, releases: { await probe.load($0) })
        await store.refreshRemote()
        await probe.reset()

        store.refreshAfterInstall(tools[0])
        store.refreshAfterInstall(tools[0])
        store.refreshAfterInstall(tools[1])
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if await probe.requests.count == 2, !store.isRefreshing { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let installRequests = await probe.requests
        XCTAssertEqual(installRequests.sorted(), tools.prefix(2).map(\.repository).sorted())

        await store.refreshRemote()
        let manualRequests = await probe.requests
        XCTAssertEqual(Array(manualRequests.dropFirst(2)).sorted(), tools.map(\.repository).sorted())
    }
}

private final class ReleasePages: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "page" })?.value
        let versions = page == "2" ? 101...101 : 1...100
        let headers = page == "2" ? nil : [
            "Link": #"</repositories/42/releases?per_page=100&page=2>; rel="next", </repositories/42/releases?page=2>; rel="last""#
        ]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        let entries: [[String: Any]] = versions.map { version in
            [
                "tag_name": "v\(version).0.0",
                "html_url": "https://pagination.example/release/\(version)",
                "draft": false,
                "prerelease": false,
                "assets": [[
                    "name": "Fixture.zip",
                    "size": 64,
                    "download_count": 1,
                    "browser_download_url": "https://pagination.example/Fixture.zip",
                ]],
            ]
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: entries)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private actor ReleaseRequests {
    private(set) var requests: [String] = []

    func load(_ repository: String) -> [Release] {
        requests.append(repository)
        return [fixtureRelease]
    }

    func reset() { requests.removeAll() }
}

private let fixtureRelease = Release(tagName: "v2.0.0", name: nil, body: nil,
                                     htmlUrl: URL(string: "https://example.invalid/releases")!,
                                     draft: false, prerelease: false, publishedAt: nil,
                                     assets: [Release.Asset(name: "Fixture.zip", size: 64, downloadCount: 1,
                                                            browserDownloadUrl: URL(string: "https://example.invalid/Fixture.zip")!)])

private func tool(_ id: String, minimum: String = "14.0") -> Tool {
    Tool(id: id, name: "Fixture", tagline: "", summary: "", category: "", repository: "fixture/\(id)",
         bundleIdentifier: "com.example.atrium.\(id)", appName: "Fixture", assetPrefix: "Fixture",
         minimumSystem: minimum, icon: nil)
}

private func makeTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

private func makeBundle(at url: URL, id: String, version: String) throws {
    let contents = url.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let info = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version]
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    try Data([0, 17, 64, 255]).write(to: contents.appendingPathComponent("payload"))
}
