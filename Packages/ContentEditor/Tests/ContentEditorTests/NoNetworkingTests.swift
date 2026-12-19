import Foundation
import Testing

/// ADR 0004 (on-device first) and #53: ContentEditor never touches the network.
@Suite struct NoNetworkingTests {
    static let sources = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Sources")

    @Test func contentEditorSourcesUseNoNetworking() throws {
        let files = try #require(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        let networking = /URLSession|URLRequest|import\s+Network|NWConnection|CFNetwork|CFStream|Socket|WKWebView|https?:\/\//
        for file in files {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where line.contains(networking) {
                Issue.record("\(file.lastPathComponent) reaches the network: \(line)")
            }
        }
    }
}
