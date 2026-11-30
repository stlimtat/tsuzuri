// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "BookLookup",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "BookLookup", targets: ["BookLookup"])],
    dependencies: [.package(path: "../EPUBCore")],
    targets: [
        .target(name: "BookLookup", dependencies: [.product(name: "EPUBCore", package: "EPUBCore")]),
        .testTarget(name: "BookLookupTests", dependencies: ["BookLookup"]),
    ]
)
