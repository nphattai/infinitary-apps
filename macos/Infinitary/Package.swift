// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "InfinitaryMac",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "InfinitaryMacCore", targets: ["InfinitaryMacCore"]),
        .executable(name: "InfinitaryMac", targets: ["InfinitaryMac"]),
    ],
    dependencies: [
        .package(path: "../../ios/Infinitary/InfinitaryKit"),
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "0.9.0"),
    ],
    targets: [
        .target(
            name: "InfinitaryMacCore",
            dependencies: [
                .product(name: "InfinitaryKit", package: "InfinitaryKit"),
                .product(name: "InfinitaryUI", package: "InfinitaryKit"),
                .product(name: "WhisperKit", package: "WhisperKit"),
            ],
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "InfinitaryMac",
            dependencies: ["InfinitaryMacCore"],
            exclude: ["Info.plist"],
            swiftSettings: [.swiftLanguageMode(.v6)],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/InfinitaryMac/Info.plist",
                ])
            ]
        ),
        .testTarget(
            name: "InfinitaryMacTests",
            dependencies: [
                "InfinitaryMacCore",
                .product(name: "InfinitaryKit", package: "InfinitaryKit"),
                .product(name: "InfinitaryUI", package: "InfinitaryKit"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "E2EMacTests",
            dependencies: [
                "InfinitaryMacCore",
                .product(name: "InfinitaryKit", package: "InfinitaryKit"),
                .product(name: "InfinitaryUI", package: "InfinitaryKit"),
            ],
            path: "Tests/E2EMacTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
