// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DailyMac",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Luma", targets: ["DailyMac"])],
    targets: [
        .target(
            name: "PureMacKit",
            path: "Vendor/PureMac/PureMac",
            exclude: ["Assets.xcassets", "Info.plist", "PureMac.entitlements"] +
                ["ar", "de", "el", "en", "es", "fa", "fr", "it", "ja", "pl", "pt-BR",
                 "ru", "uk", "zh-Hans", "zh-Hant"].map { $0 + ".lproj" }
        ),
        .testTarget(name: "PureMacKitTests", dependencies: ["PureMacKit"]),
        .executableTarget(
            name: "DailyMac",
            dependencies: ["PureMacKit"],
            path: "Sources/DailyMac",
            resources: [.process("Resources"), .copy("BrowserExtension")]
        )
    ]
)
