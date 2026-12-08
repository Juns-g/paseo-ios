// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "PaseoMobile",
    platforms: [
        .iOS(.v26),
        .macOS(.v14),
    ],
    products: [
        // xtool packs this library product as the iOS app.
        .library(name: "PaseoMobile", targets: ["PaseoMobile"]),
        .executable(name: "paseo-probe", targets: ["paseo-probe"]),
    ],
    dependencies: [
        .package(url: "https://github.com/gonzalezreal/swift-markdown-ui", exact: "2.4.1"),
        // Already pinned through MarkdownUI; the native transcript parses Markdown with it directly.
        .package(url: "https://github.com/swiftlang/swift-cmark", exact: "0.9.0"),
        // Terminal emulator for the terminal screen (iOS only).
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.6"),
    ],
    targets: [
        .target(
            name: "PaseoCore",
            dependencies: [
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
            ],
            resources: [.copy("Resources/paseo-bridge.js")]
        ),
        .target(
            name: "PaseoMobile",
            dependencies: [
                "PaseoCore",
                "PaseoMarkdownTheme",
                .product(name: "MarkdownUI", package: "swift-markdown-ui"),
                .product(name: "SwiftTerm", package: "SwiftTerm", condition: .when(platforms: [.iOS])),
            ]
        ),
        .target(
            name: "PaseoMarkdownTheme",
            dependencies: [.product(name: "MarkdownUI", package: "swift-markdown-ui")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "paseo-probe",
            dependencies: ["PaseoCore"]
        ),
        .testTarget(
            name: "PaseoCoreTests",
            dependencies: ["PaseoCore"]
        ),
    ]
)
