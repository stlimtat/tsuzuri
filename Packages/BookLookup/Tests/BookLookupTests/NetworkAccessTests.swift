import Foundation
import Testing

/// ADR 0009: BookLookup is the only module that may use the network, and only to reach Open Library and openBD. Its
/// one networking API is the live transport; everything else goes through the injected `HTTPTransport`.
@Suite struct NetworkAccessTests {
    static let sources = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Sources")
    static let transport = "URLSessionTransport.swift"

    /// Whole words, so naming `URLSessionTransport` is not a use.
    static var networking: Regex<Substring> {
        /\b(?:URLSession|URLRequest|NWConnection|NWPathMonitor|CFNetwork|CFStream|Socket)\b|import\s+Network/
    }
    /// URL literals other than the two catalogs' API and cover hosts.
    static var otherHosts: Regex<Substring> {
        /https?:\/\/(?!(?:openlibrary\.org|covers\.openlibrary\.org|api\.openbd\.jp|cover\.openbd\.jp)\/)/
    }

    var files: [URL] {
        get throws {
            try #require(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        }
    }

    static func lines(_ file: URL) throws -> [Substring] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
    }

    @Test func onlyTheLiveTransportUsesNetworkingAPIs() throws {
        let files = try files
        #expect(files.contains { $0.lastPathComponent == Self.transport })
        for file in files where file.lastPathComponent != Self.transport {
            for line in try Self.lines(file) where line.contains(Self.networking) {
                Issue.record("\(file.lastPathComponent) reaches the network outside the transport: \(line)")
            }
        }
    }

    @Test func theOnlyHostsNamedAreTheCatalogs() throws {
        for file in try files {
            for line in try Self.lines(file) where line.contains(Self.otherHosts) {
                Issue.record("\(file.lastPathComponent) names a host other than the catalogs': \(line)")
            }
        }
    }
}
