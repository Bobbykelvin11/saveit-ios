// swift-tools-version:5.9
// Lets CI run the pure-Swift unit tests (link detection + resolver parsers) with `swift test`.
// The iOS app itself is built by XcodeGen + xcodebuild.
import PackageDescription

let package = Package(
    name: "SaveItCore",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "SaveItCore", path: "Shared/Core"),
        .executableTarget(name: "saveit-probe", dependencies: ["SaveItCore"], path: "Probe"),
        .testTarget(name: "SaveItCoreTests", dependencies: ["SaveItCore"], path: "Tests/SaveItCoreTests",
                    resources: [.copy("Fixtures")]),
    ]
)
