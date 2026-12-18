// swift-tools-version:5.9
// Sill's wire protocol, vendored unchanged from https://github.com/Saffsanity/sill
// (Sources/StreamProtocol at commit 43765e5, Apache-2.0: see LICENSE). Only this target:
// the Mac host's code is not included.
import PackageDescription

let package = Package(
    name: "SillStreamProtocol",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "StreamProtocol", targets: ["StreamProtocol"])],
    targets: [.target(name: "StreamProtocol")]
)
