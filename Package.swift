// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vali",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Vali", targets: ["Vali"])],
    targets: [
        .target(name: "ValiCore"),
        .executableTarget(name: "Vali", dependencies: ["ValiCore"]),
        .testTarget(name: "ValiCoreTests", dependencies: ["ValiCore"]),
    ]
)
