// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "GameBridge",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "GameBridge", targets: ["GameBridge"]),
               .executable(name: "gamebridge-check", targets: ["GameBridgeCheck"])],
    targets: [.target(name: "GameBridgeCore"),
              .executableTarget(name: "GameBridge", dependencies: ["GameBridgeCore"]),
              .executableTarget(name: "GameBridgeCheck", dependencies: ["GameBridgeCore"]),
              .testTarget(name: "GameBridgeCoreTests", dependencies: ["GameBridgeCore"]),
              .testTarget(name: "GameBridgeModelTests", dependencies: ["GameBridge", "GameBridgeCore"])]
)
