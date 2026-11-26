// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DevPorts",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "DevPorts", path: "Sources/DevPorts"),
        .testTarget(name: "DevPortsTests", dependencies: ["DevPorts"], path: "Tests/DevPortsTests"),
    ]
)
