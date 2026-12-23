// swift-tools-version: 6.4
import PackageDescription

// What the Mac app and the iPhone app share: the pairing link, the messages
// and the encrypted connection. No dependencies, so the phone gets nothing else.
let package = Package(
    name: "SkyfallRemote",
    platforms: [.macOS(.v27), .iOS(.v26)],
    products: [.library(name: "SkyfallRemote", targets: ["SkyfallRemote"])],
    targets: [
        .target(name: "SkyfallRemote"),
        .testTarget(name: "SkyfallRemoteTests", dependencies: ["SkyfallRemote"]),
    ]
)
