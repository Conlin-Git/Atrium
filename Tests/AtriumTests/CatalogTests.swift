import Foundation
import XCTest
@testable import Atrium

final class CatalogTests: XCTestCase {
    private let resources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources")

    private func catalog() throws -> [Tool] {
        try JSONDecoder().decode([Tool].self, from: Data(contentsOf: resources.appendingPathComponent("tools.json")))
    }

    func testCatalogIncludesBothToolsWithIcons() throws {
        let tools = try catalog()
        XCTAssertEqual(tools.count, Set(tools.map(\.id)).count)
        XCTAssertEqual(tools.count, Set(tools.map(\.bundleIdentifier)).count)
        XCTAssertTrue(Set(["twig", "markpeak", "snipgo", "barfold", "misaka"]).isSubset(of: Set(tools.map(\.id))))
        for tool in tools {
            let name = try XCTUnwrap(tool.icon)
            let data = try Data(contentsOf: resources.appendingPathComponent("ToolIcons/\(name).png"))
            XCTAssertEqual(Array(data.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        }
    }

    func testAppleSiliconAndSystemCompatibility() throws {
        let tools = try catalog()
        let bar = try XCTUnwrap(tools.first { $0.id == "barfold" })
        let pet = try XCTUnwrap(tools.first { $0.id == "misaka" })
        func system(_ major: Int) -> OperatingSystemVersion {
            .init(majorVersion: major, minorVersion: 0, patchVersion: 0)
        }
        for tool in [bar, pet] {
            XCTAssertNil(tool.compatibility(on: system(26), appleSilicon: true))
            XCTAssertNotNil(tool.compatibility(on: system(26), appleSilicon: false))
        }
        XCTAssertNotNil(bar.compatibility(on: system(15), appleSilicon: true))
        XCTAssertNotNil(bar.compatibility(on: system(27), appleSilicon: true))
        XCTAssertNil(pet.compatibility(on: system(14), appleSilicon: true))
    }

    func testCatalogMatchesOnlyTheFullZipAndFeedFromTheSameRelease() throws {
        for tool in try catalog().filter({ ["barfold", "misaka"].contains($0.id) }) {
            let version = tool.id == "barfold" ? "1.2.9" : "2.0.23"
            let base = tool.releasesURL.appendingPathComponent("download/v\(version)")
            func asset(_ filename: String) -> Release.Asset {
                .init(name: filename, size: 64, downloadCount: 1, browserDownloadUrl: base.appendingPathComponent(filename))
            }
            func release(_ tag: String, _ assets: [Release.Asset]) -> Release {
                .init(tagName: tag, name: nil, body: nil, htmlUrl: tool.releasesURL,
                      draft: false, prerelease: false, publishedAt: nil, assets: assets)
            }
            let kit = asset("\(tool.name)-Updates-\(version).zip")
            let full = asset("\(tool.name)-\(version).zip")
            let feed = asset("appcast.xml")
            let tag = "v" + version
            XCTAssertEqual(release(tag, [kit, feed, full]).installer(for: tool)?.name, full.name)
            XCTAssertNil(release(tag, [kit, feed]).installer(for: tool))
            XCTAssertNil(release(tag, [full]).installer(for: tool))
            XCTAssertNil(release("v3.0.0", [full, feed]).installer(for: tool))
            XCTAssertNil(release(tag, [kit]).installer(prefix: tool.assetPrefix))
        }
    }
}
