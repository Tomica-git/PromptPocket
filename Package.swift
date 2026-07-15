// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PromptPocket",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "PromptPocket",
            path: "Sources"
        )
    ]
)
