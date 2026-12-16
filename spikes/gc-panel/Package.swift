// swift-tools-version:5.9
import PackageDescription
let package = Package(
  name: "GCPanel",
  platforms: [.macOS(.v14)],
  targets: [.executableTarget(name: "GCPanel", path: "Sources/GCPanel")]
)
