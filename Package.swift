// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ContextScribe",
    platforms: [
        .macOS(.v13)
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
    ]
)
