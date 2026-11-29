// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "GlassTubeCore",
    platforms: [.macOS(.v13)],
    products: [.library(name: "GlassTubeCore", targets: ["GlassTubeCore"])],
    targets: [
        .target(name: "GlassTubeCore", path: "App/Core"),
        .testTarget(name: "GlassTubeCoreTests", dependencies: ["GlassTubeCore"], path: "Tests/GlassTubeCoreTests", resources: [.copy("Fixtures")])
    ]
)
