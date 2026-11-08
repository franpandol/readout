// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CloudflareStatusBar",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CloudflareKit", targets: ["CloudflareKit"]),
        .executable(name: "cfsync", targets: ["cfsync"]),
    ],
    targets: [
        .target(name: "CloudflareKit", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "cfsync", dependencies: ["CloudflareKit"]),
        .testTarget(name: "CloudflareKitTests", dependencies: ["CloudflareKit"]),
    ]
)
