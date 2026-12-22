// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RenderReceipt",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "RenderReceiptCore", targets: ["RenderReceiptCore"]),
        .executable(name: "render-receipt", targets: ["RenderReceiptCLI"]),
    ],
    targets: [
        .target(name: "RenderReceiptCore"),
        .executableTarget(name: "RenderReceiptCLI", dependencies: ["RenderReceiptCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "RenderReceiptCoreTests", dependencies: ["RenderReceiptCore"]),
        .testTarget(name: "RenderReceiptCLITests", dependencies: ["RenderReceiptCLI", "RenderReceiptCore"]),
    ]
)
