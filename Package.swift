// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Modos de compilación:
// 1. Linux (`swift test`): compila iLoaderIOSCore y tests unitarios.
// 2. iOS unificado (`ILOADER_IOS_BUILD=1 APPLOADER_ENABLE_CONTAINER=1 xtool dev build -c release --ipa`):
//    enlaza libiloader_ios_core.a + CiLoaderCore + CContainerHost + libAppLoaderContainerHost.a + LiveContainerShared.framework.
// 3. iOS variante nativa sin LiveContainer (`ILOADER_IOS_BUILD=1 APPLOADER_ENABLE_CONTAINER=0 xtool dev build -c release --ipa`):
//    preserva el baseline nativo puro para rollback y comparación.
let isIOSBuild = Context.environment["ILOADER_IOS_BUILD"] == "1"
let enableContainer = isIOSBuild && (Context.environment["APPLOADER_ENABLE_CONTAINER"] != "0")
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let rustLibDir = packageRoot
    .appendingPathComponent("rust-core/target/aarch64-apple-ios/release")
    .path
let containerLibDir = packageRoot
    .appendingPathComponent("build/livecontainer")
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

    var appDeps: [Target.Dependency] = ["iLoaderIOSCore", "CiLoaderCore"]
    var appSwiftSettings: [SwiftSetting] = [.swiftLanguageMode(.v5)]
    var appLinkerFlags: [String] = [
        "-L", rustLibDir,
        "-liloader_ios_core",
    ]

    if enableContainer {
        targets.append(
            .systemLibrary(
                name: "CContainerHost",
                path: "Sources/CContainerHost"
            )
        )
        appDeps.append("CContainerHost")
        appSwiftSettings.append(.define("APPLOADER_LIVECONTAINER"))
        appLinkerFlags.append(contentsOf: [
            "-L", containerLibDir,
            "-lAppLoaderContainerHost",
            "-F", containerLibDir,
            "-framework", "LiveContainerShared",
            "-Xlinker", "-rpath",
            "-Xlinker", "@executable_path/Frameworks",
            "-Xlinker", "-U",
            "-Xlinker", "_OBJC_CLASS_$__UIFluidSliderInteraction",
            "-Xlinker", "-U",
            "-Xlinker", "_OBJC_CLASS_$_NSExtension",
        ])
    }

    targets.append(
        .target(
            name: "iLoaderIOS",
            dependencies: appDeps,
            path: "Sources/iLoaderIOSApp",
            swiftSettings: appSwiftSettings,
            linkerSettings: [
                .unsafeFlags(appLinkerFlags),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation"),
                .linkedFramework("UIKit"),
                .linkedFramework("SafariServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("CoreMedia"),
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
