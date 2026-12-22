// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ContentEditor",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "ContentEditor", targets: ["ContentEditor"])],
    dependencies: [
        .package(path: "../EPUBCore"),
        .package(path: "../ComicStructure"),
        // The code editor (#53, #67). Runestone is UIKit only, so the Mac builds and tests leave it out.
        .package(url: "https://github.com/simonbs/Runestone.git", exact: "0.5.2"),
        // What Runestone 0.5.2 parses with; pinned here at the version it resolves.
        .package(url: "https://github.com/tree-sitter/tree-sitter", exact: "0.20.9"),
    ],
    targets: [
        .target(name: "ContentEditor", dependencies: [
            .product(name: "EPUBCore", package: "EPUBCore"),
            .product(name: "ComicStructure", package: "ComicStructure"),
            .product(name: "Runestone", package: "Runestone", condition: .when(platforms: [.iOS])),
            .product(name: "TreeSitter", package: "tree-sitter"),
            "TreeSitterHTML", "TreeSitterCSS", "TreeSitterXML",
        ], resources: [.copy("Grammars")]),
        // Vendored by scripts/vendor-tree-sitter-grammars.sh.
        .target(name: "TreeSitterHTML", exclude: ["LICENSE"]),
        .target(name: "TreeSitterCSS", exclude: ["LICENSE"]),
        .target(name: "TreeSitterXML", exclude: ["LICENSE"]),
        .testTarget(name: "ContentEditorTests", dependencies: ["ContentEditor"]),
    ]
)
