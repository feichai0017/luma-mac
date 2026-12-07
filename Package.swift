// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DailyMac",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Luma", targets: ["DailyMac"])],
    targets: [
        .executableTarget(
            name: "DailyMac",
            path: "Sources/DailyMac",
            resources: [.process("Resources"), .copy("BrowserExtension")]
        )
    ]
)
