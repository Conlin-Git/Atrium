import CryptoKit
import XCTest
@testable import Atrium

final class SparklePackageTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()
    private var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }
    private let bytes = Data("release".utf8)
    private let location = "https://example.org/releases/download/v1.2.3/Misaka-1.2.3.zip"

    private var fields: String {
        "<sparkle:version>43</sparkle:version><sparkle:shortVersionString>1.2.3</sparkle:shortVersionString>"
    }

    private func enclosure() throws -> String {
        let signature = try key.signature(for: bytes).base64EncodedString()
        return #"<enclosure url="\#(location)" type="application/octet-stream" length="7" sparkle:edSignature="\#(signature)" />"#
    }

    private func feed(_ first: String, next: String = "") -> String {
        """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
          <channel><item>\(first)</item>\(next)</channel>
        </rss>
        """
    }

    private func parse(_ xml: String, archive: String? = nil) throws -> SparklePackage {
        try SparklePackage.parse(Data(xml.utf8), prefix: "Misaka",
                                 remoteArchive: XCTUnwrap(URL(string: archive ?? location)), publicKey: publicKey)
    }

    func testFullPackageSignatureAndLengthBeforeExtraction() throws {
        let delta = #"<sparkle:deltas><enclosure sparkle:deltaFrom="42" url="old.delta"/></sparkle:deltas>"#
        let xml = feed(fields + delta + (try enclosure()), next: "<item><sparkle:version>44</sparkle:version></item>")
        let package = try parse(xml)
        XCTAssertEqual(package.version, "1.2.3")
        XCTAssertEqual(package.build, "43")
        XCTAssertEqual(package.filename, "Misaka-1.2.3.zip")
        XCTAssertEqual(package.size, bytes.count)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try bytes.write(to: file)
        try package.verify(file, publicKey: publicKey)
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        XCTAssertThrowsError(try package.verify(file, publicKey: other))
        try Data("releasX".utf8).write(to: file)
        XCTAssertThrowsError(try package.verify(file, publicKey: publicKey))
        try (bytes + [0]).write(to: file)
        XCTAssertThrowsError(try package.verify(file, publicKey: publicKey))
    }

    func testOnlyPrimaryEnclosureOfFirstItemIsUsable() throws {
        let entry = try enclosure()
        let second = "<item>\(fields)\(entry)</item>"
        XCTAssertThrowsError(try parse(feed(fields, next: second)))
        XCTAssertThrowsError(try parse(feed(fields + "<sparkle:deltas>\(entry)</sparkle:deltas>")))
        XCTAssertThrowsError(try parse(feed(fields + entry.replacingOccurrences(of: "url=", with: "sparkle:deltaFrom=\"2\" url="))))
        XCTAssertThrowsError(try parse(feed(fields + entry + entry)))
        XCTAssertThrowsError(try parse(feed(fields + fields + entry)))
        XCTAssertThrowsError(try parse(feed(fields + "<description>\(entry)</description>")))
    }

    func testBarFoldRequiresAuthenticatedFeedBytesAndExactFooter() throws {
        let url = try XCTUnwrap(URL(string: location.replacingOccurrences(of: "Misaka-", with: "BarFold-")))
        let text = feed("<description>更新说明</description>" + fields + (try enclosure()))
            .replacingOccurrences(of: location, with: url.absoluteString)
        let body = Data(text.utf8)
        let signature = try key.signature(for: body).base64EncodedString()
        let footer = "<!-- sparkle-signatures:\nedSignature: \(signature)\nlength: \(body.count)\n-->\n"
        func read(_ xml: String) throws -> SparklePackage {
            try SparklePackage.parse(Data(xml.utf8), prefix: "BarFold", remoteArchive: url, publicKey: publicKey)
        }
        XCTAssertEqual(try read(text + footer).filename, "BarFold-1.2.3.zip")
        XCTAssertThrowsError(try read(text))
        XCTAssertThrowsError(try read(text.replacingOccurrences(of: "更新说明", with: "修改说明") + footer))
        XCTAssertThrowsError(try read(text + footer.replacingOccurrences(of: "length: ", with: "length: 0")))
        XCTAssertThrowsError(try read(text + footer + "<!-- trailing -->"))
    }

    func testOnlyExpectedHTTPSArchiveAndExactFilenameAreAllowed() throws {
        let xml = feed(fields + (try enclosure()))
        XCTAssertThrowsError(try parse(xml.replacingOccurrences(of: "example.org", with: "other.example.org")))
        for url in [
            location.replacingOccurrences(of: "https:", with: "http:"),
            location.replacingOccurrences(of: "Misaka-", with: "Other-"),
            location.replacingOccurrences(of: "Misaka-", with: "../Misaka-"),
            location.replacingOccurrences(of: "Misaka-", with: "%2e%2e/Misaka-"),
            location.replacingOccurrences(of: "1.2.3.zip", with: "1.2.4.zip"),
            location + "#part", location + "?q=1", location + "/", "./Misaka-1.2.3.zip",
        ] {
            XCTAssertThrowsError(try parse(xml.replacingOccurrences(of: location, with: url), archive: url), url)
        }
    }

    func testRejectsMalformedXMLAndUnboundedInput() throws {
        let xml = feed(fields + (try enclosure()))
        for bad in [
            String(xml.dropLast()), xml + "<item/>", fields,
            "<!DOCTYPE rss SYSTEM \"urn:invalid\">" + xml,
            "<!DOCTYPE rss [<!ENTITY n \"12\">]>" + xml,
            xml.replacingOccurrences(of: "andymatuschak.org", with: "example.org"),
            xml.replacingOccurrences(of: ">43<", with: ">-1<"),
            xml.replacingOccurrences(of: "length=\"7\"", with: "length=\"0\""),
            xml.replacingOccurrences(of: "length=\"7\"", with: "length=\"999999999\""),
            xml.replacingOccurrences(of: "sparkle:edSignature", with: "missing"),
            xml + String(repeating: " ", count: 1_048_576),
        ] {
            XCTAssertThrowsError(try parse(bad))
        }
    }

    func testEachToolUsesItsOwnReleaseAndSigningIdentity() throws {
        let sources: [Installer.SparkleSource] = [.barFold, .misaka]
        XCTAssertNotEqual(sources[0].publicKey, sources[1].publicKey)
        XCTAssertNotEqual(sources[0].fingerprint, sources[1].fingerprint)
        for source in sources {
            let name = source.name
            let tool = Tool(id: name.lowercased(), name: name, tagline: "", summary: "", category: "",
                            repository: "Conlin-Git/\(name)", bundleIdentifier: source.rawValue,
                            appName: name, assetPrefix: name, minimumSystem: "13.0", icon: nil)
            let base = "https://github.com/Conlin-Git/\(name)/releases/download/v1.3.0/"
            let filename = "\(name)-1.3.0.zip"
            func asset(_ url: String) -> Release.Asset {
                Release.Asset(name: filename, size: bytes.count, downloadCount: 1, browserDownloadUrl: URL(string: url)!)
            }
            XCTAssertEqual(try source.appcastURL(for: tool, asset: asset(base + filename)).absoluteString, base + "appcast.xml")
            for other in [
                base.replacingOccurrences(of: "github.com", with: "example.org"),
                base.replacingOccurrences(of: "Conlin-Git", with: "someone"),
                base.replacingOccurrences(of: "/v1.3.0/", with: "/v1.2.9/"),
                base.replacingOccurrences(of: "/v1.3.0/", with: "/latest/"),
            ] {
                XCTAssertThrowsError(try source.appcastURL(for: tool, asset: asset(other + filename)))
            }
            XCTAssertThrowsError(try source.appcastURL(for: tool, asset: asset(base + "other.zip")))
        }
    }

    func testSignedBundleMetadataMustMatchFeedAndPinnedKey() throws {
        let package = try parse(feed(fields + (try enclosure())))
        let source = Installer.SparkleSource.misaka
        let info = ["CFBundleIdentifier": source.rawValue, "SUPublicEDKey": source.publicKey,
                    "CFBundleShortVersionString": package.version, "CFBundleVersion": package.build]
        try source.checkMetadata(info, package: package)
        for name in info.keys {
            var modified = info
            modified[name] = "changed"
            XCTAssertThrowsError(try source.checkMetadata(modified, package: package))
        }
    }

    func testOnlyLegacyBarFoldCanUseCertificateMigrationAndDowngradesAreRejected() throws {
        let new = SparklePackage(version: "1.3.0", build: "14", filename: "BarFold-1.3.0.zip", size: 7, signature: "")
        let source = Installer.SparkleSource.barFold
        func old(_ version: String = "1.2.8", _ build: String = "13") -> [String: String] {
            ["CFBundleIdentifier": source.rawValue, "SUPublicEDKey": source.publicKey,
             "CFBundleShortVersionString": version, "CFBundleVersion": build]
        }
        XCTAssertTrue(try source.needsLegacyCertificate(old(), package: new))
        XCTAssertFalse(try source.needsLegacyCertificate(old("1.2.9"), package: new))
        XCTAssertFalse(try source.needsLegacyCertificate(old("1.3.0", "14"), package: new))
        XCTAssertThrowsError(try source.needsLegacyCertificate(old("1.4.0"), package: new))
        XCTAssertThrowsError(try source.needsLegacyCertificate(old("1.2.8", "15"), package: new))
        XCTAssertThrowsError(try source.needsLegacyCertificate(old("1.2.8", "x"), package: new))
        XCTAssertThrowsError(try source.needsLegacyCertificate(old("-1.2.8"), package: new))
        let other = Installer.SparkleSource.misaka
        var changed = old()
        changed["CFBundleIdentifier"] = other.rawValue
        XCTAssertThrowsError(try source.needsLegacyCertificate(changed, package: new))
        changed["SUPublicEDKey"] = other.publicKey
        XCTAssertFalse(try other.needsLegacyCertificate(changed, package: new))
        changed["CFBundleIdentifier"] = source.rawValue
        XCTAssertThrowsError(try source.needsLegacyCertificate(changed, package: new))
    }
}
