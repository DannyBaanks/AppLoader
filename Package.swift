// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Dos modos, igual que ISyWebKit:
// - Linux (`swift test`): compila iLoaderIOSCore (lógica pura, validación, modelos, historial) y sus tests.
// - iOS (`ILOADER_IOS_BUILD=1 xtool dev build -c release --ipa`): enlaza libiloader_ios_core.a
//   (Rust aarch64-apple-ios) + CiLoaderCore + iLoaderIOS (app SwiftUI).
let isIOSBuild = Context.environment["ILOADER_IOS_BUILD"] == "1"
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let rustLibDir = packageRoot
    .appendingPathComponent("rust-core/target/aarch64-apple-ios/release")
    .path

var targets: [Target] = [
    .target(
        name: "iLoaderIOSCore",
        path: "Sources/iLoaderIOSCore",
        swiftSettings: [.swiftLanguageMode(.v5)]
    )
]

var products: [Product] = isIOSBuild
    ? [.library(name: "iLoaderIOS", targets: ["iLoaderIOS"])]
    : [.library(name: "iLoaderIOSCore", targets: ["iLoaderIOSCore"])]

if isIOSBuild {
    targets.append(
        .systemLibrary(
            name: "CiLoaderCore",
            path: "Sources/CiLoaderCore"
        )
    )
    targets.append(
        .target(
            name: "iLoaderIOS",
            dependencies: ["iLoaderIOSCore", "CiLoaderCore"],
            path: "Sources/iLoaderIOSApp",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags([
                    "-L", rustLibDir,
                    "-liloader_ios_core",
                ]),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("BackgroundTasks"),
                .linkedLibrary("resolv"),
                .linkedLibrary("c"),
            ]
        )
    )
} else {
    targets.append(
        .testTarget(
            name: "iLoaderIOSCoreTests",
            dependencies: ["iLoaderIOSCore"],
            path: "Tests/iLoaderIOSCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    )
}

let package = Package(
    name: "iLoaderIOS",
    platforms: [.iOS(.v16)],
    products: products,
    targets: targets
)
