import Foundation

/// 只读取首个版本的完整安装包。签名公钥由 Atrium 提供，清单不能指定公钥。
struct SparklePackage: Sendable {
    let version: String
    let build: String
    let filename: String
    let size: Int
    let signature: String

    static let maximumSize = 256 * 1024 * 1024
    static let maximumFeedSize = 1_048_576
    private typealias Invalid = UpdateSignature.Invalid

    static func parse(_ data: Data, prefix: String, remoteArchive: URL, publicKey: String) throws -> SparklePackage {
        guard !data.isEmpty, data.count <= maximumFeedSize, Data(base64Encoded: publicKey)?.count == 32,
              !prefix.isEmpty, prefix.utf8.count <= 80,
              prefix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              !data.contains(0), String(data: data, encoding: .utf8) != nil,
              data.range(of: Data("<!DOCTYPE".utf8)) == nil,
              data.range(of: Data("<!ENTITY".utf8)) == nil else { throw Invalid() }
        if prefix == "BarFold" { try verifyFeedSignature(data, publicKey: publicKey) }

        let reader = FeedReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        guard parser.parse(), parser.parserError == nil, reader.finished,
              let version = reader.fields["sparkle:shortVersionString"],
              let build = reader.fields["sparkle:version"], let number = Int(build), number > 0, String(number) == build,
              let info = reader.enclosure, let url = info["url"],
              let length = info["length"], let size = Int(length), String(size) == length,
              (1...maximumSize).contains(size),
              let signature = info["sparkle:edSignature"], signature.utf8.count == 88,
              Data(base64Encoded: signature)?.count == 64 else { throw Invalid() }
        guard isVersion(version) else { throw Invalid() }

        let filename = "\(prefix)-\(version).zip"
        guard url == remoteArchive.absoluteString, remoteArchive.scheme == "https",
              remoteArchive.host?.isEmpty == false, remoteArchive.user == nil, remoteArchive.password == nil,
              remoteArchive.query == nil, remoteArchive.fragment == nil,
              !url.contains("%"), url.hasSuffix("/" + filename),
              !remoteArchive.path.contains("//"), !remoteArchive.path.contains("/../"),
              !remoteArchive.path.contains("/./") else { throw Invalid() }
        return SparklePackage(version: version, build: build, filename: filename, size: size, signature: signature)
    }

    // sign_update 对尾注前的所有原始字节签名，包括 XML 声明和中文更新说明。
    private static func verifyFeedSignature(_ data: Data, publicKey: String) throws {
        let marker = Data("<!-- sparkle-signatures:\nedSignature: ".utf8)
        guard let range = data.range(of: marker) else { throw Invalid() }
        let body = data[..<range.lowerBound]
        let tail = data[range.upperBound...]
        guard tail.count <= 128, let footer = String(data: tail, encoding: .utf8) else { throw Invalid() }
        let signature = String(footer.prefix(88))
        let expected = "\(signature)\nlength: \(body.count)\n-->"
        guard footer == expected || footer == expected + "\n" else { throw Invalid() }
        try UpdateSignature.verify(body, signature: signature, publicKey: publicKey)
    }

    static func isVersion(_ version: String) -> Bool {
        guard version.utf8.count <= 80 else { return false }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return (2...4).contains(parts.count) && parts.allSatisfy { part in
            guard let value = Int(part), value >= 0 else { return false }
            return String(value) == part
        }
    }

    func verify(_ archive: URL, publicKey: String) throws {
        guard archive.isFileURL, (1...Self.maximumSize).contains(size) else { throw Invalid() }
        let info = try archive.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false, info.fileSize == size else { throw Invalid() }
        let bytes = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard bytes.count == size else { throw Invalid() }
        try UpdateSignature.verify(bytes, signature: signature, publicKey: publicKey)
    }

    private final class FeedReader: NSObject, XMLParserDelegate {
        private let item = ["rss", "channel", "item"]
        private var path: [String] = []
        private var field: String?
        var finished = false
        var fields: [String: String] = [:]
        var enclosure: [String: String]?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attrs: [String: String]) {
            guard path.count < 32, field == nil, attrs["xmlns"] == nil else { return parser.abortParsing() }
            if path.isEmpty {
                guard name == "rss", attrs["xmlns:sparkle"] == "http://www.andymatuschak.org/xml-namespaces/sparkle"
                else { return parser.abortParsing() }
            } else if attrs["xmlns:sparkle"] != nil { return parser.abortParsing() }
            defer { path.append(name) }
            guard !finished, path == item else { return }
            switch name {
            case "sparkle:shortVersionString", "sparkle:version":
                guard fields[name] == nil else { return parser.abortParsing() }
                fields[name] = ""
                field = name
            case "enclosure":
                guard enclosure == nil, !attrs.keys.contains(where: { $0.hasPrefix("sparkle:delta") })
                else { return parser.abortParsing() }
                enclosure = attrs
                field = name
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard let field else { return }
            guard field != "enclosure", string.utf8.count <= 80 else { return parser.abortParsing() }
            let text = (fields[field] ?? "") + string
            guard text.utf8.count <= 80 else { return parser.abortParsing() }
            fields[field] = text
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if field != nil { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
            if path == item { finished = true }
            field = nil
            if !path.isEmpty { path.removeLast() }
        }
    }
}
