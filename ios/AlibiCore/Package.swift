// swift-tools-version: 5.9
// Platform-neutral core of the Alibi iOS app: routing, motion simulation, search and the
// bridge protocol. Foundation only, so it also builds and tests on Windows and Linux.
import PackageDescription

let package = Package(
    name: "AlibiCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "AlibiCore", targets: ["AlibiCore"]),
    ],
    targets: [
        .target(name: "AlibiCore"),
        .testTarget(name: "AlibiCoreTests", dependencies: ["AlibiCore"]),
    ]
)
