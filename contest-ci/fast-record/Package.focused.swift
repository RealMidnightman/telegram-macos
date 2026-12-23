// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "Loom", targets: [
    .target(name: "LoomPortableSIMD"),
    .target(name: "LoomSIMD", dependencies: ["LoomPortableSIMD"]),
    .target(name: "LoomGeometry"),
    .target(name: "LoomCoreAnimation", dependencies: ["LoomGeometry"]),
    .target(name: "LoomGame", dependencies: ["LoomSIMD"]),
    .target(name: "LoomWireBytes"),
    .systemLibrary(name: "LoomZlib"),
    .target(name: "LoomTiledImport", dependencies: ["LoomSIMD","LoomGame","LoomWireBytes","LoomZlib"]),
    .target(name: "LoomCore", dependencies: ["LoomCoreAnimation","LoomGeometry","LoomSIMD","LoomGame","LoomWireBytes"], swiftSettings: [.define("LOOM_FAST_RECORD_SCREEN")]),
    .target(name: "LoomCompiler", dependencies: ["LoomGeometry","LoomCore","LoomGame","LoomTiledImport"], resources: [.copy("Docs")]),
    .testTarget(name: "LoomTests", dependencies: ["LoomCore","LoomCompiler"], path: "FocusTests"),
])
