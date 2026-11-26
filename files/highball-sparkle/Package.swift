// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Sparkle",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Sparkle", targets: ["Sparkle"])
    ],
    targets: [
        .target(name: "Sparkle")
    ]
)
