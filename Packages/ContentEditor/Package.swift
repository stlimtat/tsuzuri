// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ContentEditor",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "ContentEditor", targets: ["ContentEditor"])],
    dependencies: [.package(path: "../EPUBCore"), .package(path: "../ComicStructure")],
    targets: [
        .target(name: "ContentEditor", dependencies: [
            .product(name: "EPUBCore", package: "EPUBCore"),
            .product(name: "ComicStructure", package: "ComicStructure"),
        ]),
        .testTarget(name: "ContentEditorTests", dependencies: ["ContentEditor"]),
    ]
)
