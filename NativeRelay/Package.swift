// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HarklightNativeRelay",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "HarklightNativeRelay", targets: ["HarklightNativeRelay"])],
    dependencies: [.package(path: "../AttentionDomain")],
    targets: [
        .target(name: "HarklightNativeRelay", dependencies: [
            .product(name: "AttentionDomain", package: "AttentionDomain")
        ]),
        .testTarget(name: "HarklightNativeRelayTests", dependencies: ["HarklightNativeRelay", "AttentionDomain"]),
        // The app library suite (e2e): runs on a Mac against a real Server
        // started by the e2e stack fixture. `e2e/run` drives it; without a
        // stack every test skips.
        .testTarget(name: "HarklightNativeRelayE2ETests", dependencies: ["HarklightNativeRelay", "AttentionDomain"],
                    path: "Tests/E2E")
    ]
)
