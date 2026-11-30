// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TossPortfolio",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "TossPortfolio",
            path: "Sources/TossPortfolio",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
