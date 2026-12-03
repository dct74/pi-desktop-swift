// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PiDesk",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PiDesk", targets: ["PiDesk"]),
        .library(name: "PiDeskCore", targets: ["PiDeskCore"]),
    ],
    targets: [
        .target(
            name: "PiDeskCore",
            path: "Sources/PiDeskCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "PiDesk",
            dependencies: ["PiDeskCore"],
            path: "Sources/PiDesk",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PiDeskTests",
            dependencies: ["PiDeskCore", "PiDesk"],
            path: "Tests/PiDeskTests",
            exclude: ["Fixtures"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
