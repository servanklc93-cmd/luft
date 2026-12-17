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

// The WebAssembly build for the site: LUFT_WEB=1 swift build --swift-sdk <wasm sdk> --product luft-web
if Context.environment["LUFT_WEB"] != nil {
    package.targets.append(.executableTarget(
        name: "LuftWeb", dependencies: ["Luft"], path: "Sources/Web",
        linkerSettings: [.unsafeFlags(["-Xclang-linker", "-mexec-model=reactor"])]))
    package.products.append(.executable(name: "luft-web", targets: ["LuftWeb"]))
}
