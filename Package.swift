// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Auth",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "AuthCore", path: "Sources/AuthCore"),
        .executableTarget(name: "Auth", dependencies: ["AuthCore"], path: "Sources/Auth"),
    ]
)
