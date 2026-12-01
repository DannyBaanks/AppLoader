// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GuestProbe",
    platforms: [.iOS(.v16)],
    products: [
        .library(name: "GuestProbe", targets: ["GuestProbe"])
    ],
    targets: [
        .target(
            name: "GuestProbe",
            path: "Sources/GuestProbe",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
