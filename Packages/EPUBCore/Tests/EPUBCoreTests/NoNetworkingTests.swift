import Foundation
import Testing

/// ADR 0004 (on-device first) and the book-track brief: EPUBCore never touches the network, and libxml2 never loads
/// a DTD, an external entity or a URL on its behalf.
@Suite struct NoNetworkingTests {
    static let sources = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Sources")

    /// Networking APIs, libxml2's own HTTP/FTP and file loaders, and URL literals other than the XML namespace and
    /// algorithm identifiers EPUB uses, and the XHTML 1.1 DTD's system identifier, which new files name and libxml2
    /// never loads.
    static var networking: Regex<Substring> {
        /URLSession|URLRequest|import\s+Network|NWConnection|NWPathMonitor|CFNetwork|CFStream|Socket|xmlNano|xmlIOHTTP|xmlIOFTP|xmlReadFile|xmlCtxtReadFile|xmlParseFile|xmlReadIO|xmlLoadExternalEntity|https?:\/\/(?!www\.idpf\.org\/|purl\.org\/dc\/|ns\.adobe\.com\/|id\.loc\.gov\/|www\.w3\.org\/1999\/xhtml"|www\.w3\.org\/TR\/xhtml11\/DTD\/xhtml11\.dtd")/
    }

    /// Parser options that would substitute entities, load or apply DTDs, follow XIncludes or lift size limits.
    static var unsafeParserOptions: Regex<Substring> {
        /XML_PARSE_(?:NOENT|DTDLOAD|DTDATTR|DTDVALID|XINCLUDE|HUGE|RECOVER)/
    }

    var files: [URL] {
        get throws {
            try #require(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        }
    }

    @Test func epubCoreSourcesUseNoNetworking() throws {
        let files = try files
        #expect(!files.isEmpty)
        for file in files {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                if line.contains(Self.networking) { Issue.record("\(file.lastPathComponent) reaches the network: \(line)") }
                if line.contains(Self.unsafeParserOptions) { Issue.record("\(file.lastPathComponent) loosens libxml2: \(line)") }
            }
        }
    }

    @Test func libxml2IsToldNeverToUseTheNetwork() throws {
        let sources = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        #expect(sources.contains("XML_PARSE_NONET"))
    }
}
