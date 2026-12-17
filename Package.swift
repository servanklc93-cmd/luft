// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "luft",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Luft", targets: ["Luft"]),
        .executable(name: "luft", targets: ["LuftCLI"]),
        .executable(name: "luft-lab", targets: ["LuftLab"]),
    ],
    targets: [
        // the engine: no Foundation, so that it also compiles to WebAssembly
        .target(name: "Luft"),
        .executableTarget(name: "LuftCLI", dependencies: ["Luft"], path: "Sources/CLI"),
        .executableTarget(name: "LuftLab", dependencies: ["Luft"], path: "Sources/Lab"),
        .testTarget(name: "LuftTests", dependencies: ["Luft"]),
    ]
)
