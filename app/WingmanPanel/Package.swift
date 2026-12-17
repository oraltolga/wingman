// swift-tools-version:6.2
import PackageDescription
let package = Package(
  name: "WingmanPanel",
  platforms: [.macOS("14.4")],
  dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.17.7", traits: [])],
  targets: [.executableTarget(name: "WingmanPanel", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")], path: "Sources/WingmanPanel",
                              swiftSettings: [.swiftLanguageMode(.v5)])]
)
