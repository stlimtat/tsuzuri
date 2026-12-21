import Foundation
import Testing

/// ADR 0004 (on-device first) and #53: ContentEditor never touches the network. Its one web view, the preview, loads
/// only the book's own files through its own URL scheme; `BookPreviewTests` shows that nothing else loads.
@Suite struct NoNetworkingTests {
    static let sources = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Sources")

    static var networking: Regex<Substring> { /URLSession|URLRequest|import\s+Network|NWConnection|CFNetwork|CFStream|Socket|WKWebView|https?:\/\// }

    /// What the preview may write, and only in `BookPreview.swift`: its web view, and the load of its own page.
    static var preview: Regex<Substring> { /WKWebView|webView\.load\(URLRequest\(url: url\)\)/ }

    @Test func contentEditorSourcesUseNoNetworking() throws {
        let files = try #require(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for file in files {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                var checked = String(line)
                if file.lastPathComponent == "BookPreview.swift" { checked.replace(Self.preview, with: "") }
                if checked.contains(Self.networking) { Issue.record("\(file.lastPathComponent) reaches the network: \(line)") }
            }
        }
    }

    /// A check of the source, not of what loads: the scan above lets the preview's web view and its one load call
    /// through, so this holds that exemption to the one call. That the load reaches nothing outside the book is
    /// `BookPreviewTests.aHostileBookConnectsNowhereAndRunsNoScript`.
    @Test func theScansExemptionCoversThePreviewsOneLoadOnly() throws {
        let source = try String(contentsOf: Self.sources.appending(path: "ContentEditor/BookPreview.swift"), encoding: .utf8)
        let loads = source.matches(of: /webView\.load\w*\(/).count
        #expect(loads == 1, "The preview loads something besides its own page")
        #expect(source.contains("webView.load(URLRequest(url: url))"))
    }
}
