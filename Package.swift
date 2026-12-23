// swift-tools-version: 6.0
import PackageDescription
import Foundation

private let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Scripts")
private let adjacentScripts = (try? FileManager.default.contentsOfDirectory(atPath: scripts.path)) ?? []

let package = Package(
    name: "AgentComputerUse",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "AgentCUACore", targets: ["AgentCUACore"]),
        .executable(name: "AgentCUAApp", targets: ["AgentCUAApp"]),
        .executable(name: "AgentCUABenchmark", targets: ["AgentCUABenchmark"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "AgentCUACore",
            dependencies: [],
            resources: [.copy("Resources/session-widget.html")]
        ),
        .executableTarget(
            name: "AgentCUAApp",
            dependencies: ["AgentCUACore"],
            path: "Sources/AgentCUAApp"
        ),
        .executableTarget(
            name: "AgentCUABenchmark",
            dependencies: ["AgentCUACore"],
            path: "Scripts",
            exclude: adjacentScripts.filter { $0 != "benchmark-local.swift" },
            sources: ["benchmark-local.swift"]
        ),
        .testTarget(name: "AgentCUACoreTests", dependencies: ["AgentCUACore"]),
        .testTarget(name: "AgentCUAAppTests", dependencies: ["AgentCUAApp", "AgentCUACore"]),
    ],
    swiftLanguageModes: [.v6]
)
