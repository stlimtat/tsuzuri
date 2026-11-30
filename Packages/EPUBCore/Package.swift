// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "EPUBCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "EPUBCore", targets: ["EPUBCore"])],
    dependencies: [.package(path: "../Archive")],
    targets: [
        // libxml2 comes from the SDK, which ships its headers and a `libxml2` module map on iOS and macOS.
        .target(
            name: "EPUBCore",
            dependencies: [.product(name: "Archive", package: "Archive")],
            linkerSettings: [.linkedLibrary("xml2")]
        ),
        .testTarget(name: "EPUBCoreTests", dependencies: ["EPUBCore"]),
    ]
)
