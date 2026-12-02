// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DownKyiMac",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "DownKyiMac"),
        .testTarget(name: "DownKyiMacTests", dependencies: ["DownKyiMac"])
    ]
)
