// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Atrium",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Atrium", path: "Sources/Atrium"),
        .testTarget(name: "AtriumTests", dependencies: ["Atrium"]),
    ]
)
