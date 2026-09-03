// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ContextScribe",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(
            name: "ContextScribe",
            targets: ["ContextScribe"]
        )
    ],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "ContextScribe",
            dependencies: [],
            path: "ContextScribe",
            exclude: [
                "Info.plist",
                "ContextScribe.entitlements"
            ],
            resources: [
                .process("Assets.xcassets"),
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "ContextScribeTests",
            dependencies: ["ContextScribe"],
            path: "ContextScribeTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
