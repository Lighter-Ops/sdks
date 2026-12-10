// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LighterOps",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "LighterOps", targets: ["LighterOps"])],
    targets: [.target(name: "LighterOps")]
)
