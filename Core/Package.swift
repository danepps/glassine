// swift-tools-version:5.9
import PackageDescription

// Keep the reader separate from the root package so Sparkle never enters an
// iOS build. The converter and its C interface also build on non-Apple hosts.
let markdown = Target.Dependency.product(name: "Markdown", package: "swift-markdown")
let strictConcurrency: [SwiftSetting] = [.unsafeFlags(["-strict-concurrency=complete"])]

let package = Package(
    name: "GlassineCore",
    // `.iOS(.v18)` needs tools-version 6.0; the string form says the same thing
    // and keeps this manifest on 5.9, like the root's.
    platforms: [.macOS(.v14), .iOS("18.0")],
    products: [
        .library(name: "GlassineMarkdown", targets: ["GlassineMarkdown"]),
        .library(name: "GlassineMarkdownC", type: .dynamic, targets: ["GlassineMarkdownC"])
    ],
    dependencies: [
        // Pinned by revision: swift-markdown's own manifest depends on
        // swift-cmark by *branch*, so SwiftPM refuses a version range and the
        // revision is spelled out. This is the only declaration of the
        // dependency; the root manifest gets it through this package. After
        // changing the revision, resolve both packages so the root
        // Package.resolved and Core/Package.resolved record the same one.
        .package(url: "https://github.com/swiftlang/swift-markdown.git",
                 revision: "27b7fc1a19068bcea3d2072db0ce86360d1400ed")
    ],
    targets: [
        .target(
            name: "GlassineMarkdown",
            dependencies: [markdown],
            path: "Sources/GlassineMarkdown",
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "GlassineMarkdownC",
            dependencies: ["GlassineMarkdown"],
            path: "Sources/GlassineMarkdownC",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "GlassineMarkdownTests",
            dependencies: ["GlassineMarkdown", "GlassineMarkdownC", markdown],
            path: "Tests/GlassineMarkdownTests"
        )
    ]
)

// The manifest runs on the Mac for both macOS and iOS builds.
#if os(macOS)
package.products.append(.library(name: "GlassineCore", targets: ["GlassineCore"]))
package.targets += [
    .target(
        name: "GlassineCore",
        dependencies: ["GlassineMarkdown"],
        path: "Sources/GlassineCore",
        swiftSettings: strictConcurrency
    ),
    .testTarget(
        name: "GlassineCoreTests",
        dependencies: ["GlassineCore", markdown],
        path: "Tests/GlassineCoreTests"
    )
]
#endif
