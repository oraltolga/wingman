// swift-tools-version:6.2
import PackageDescription
let package = Package(
  name: "WingmanListen",
  platforms: [.macOS(.v14)],
  dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.17.7", traits: [])],
  targets: [.executableTarget(name: "WingmanListen", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")], path: "Sources/WingmanListen",
                              swiftSettings: [.swiftLanguageMode(.v5)])]
)
