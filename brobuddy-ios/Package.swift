// swift-tools-version: 5.8
import PackageDescription

let package = Package(
    name: "BroBuddyApp",
    platforms: [
        // whisper.xcframework is built for iOS 16.4 / macOS 13.3.
        .iOS("16.4"),
        .macOS("13.3")
    ],
    products: [
        .executable(
            name: "BroBuddyApp",
            targets: ["BroBuddyApp"]
        )
    ],
    targets: [
        .executableTarget(
            name: "BroBuddyApp",
            dependencies: ["whisper"],
            path: "BroBuddyApp",
            exclude: [
                "Info.plist",
                "BroBuddyApp.entitlements",
                "LaunchScreen.storyboard"
            ],
            resources: [
                .process("Resources")
            ]
        ),
        // Run scripts/fetch_whisper.sh first; the build scripts do it for you.
        .binaryTarget(name: "whisper", path: "Vendor/whisper.xcframework"),
        .testTarget(
            name: "BroBuddyAppTests",
            dependencies: ["BroBuddyApp"],
            path: "Tests/BroBuddyAppTests"
        )
    ]
)
