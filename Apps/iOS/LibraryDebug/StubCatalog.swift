import BookLookup
import Foundation

/// The catalogs as a UI test launch sees them: the recorded responses its launch names, read from the app's bundle,
/// so a test never reaches the network. Each request gets the first named response for its catalog and kind:
///
/// - an Open Library search: an `openlibrary-` file other than the work record, but not an `openlibrary-search-` one
///   for an ISBN lookup, nor an `openlibrary-isbn-` one for a name and author search
/// - an Open Library work record: `openlibrary-work.json`
/// - openBD: an `openbd-` file
/// - a cover: a `.png` or `.jpg` file
///
/// A request with none named gets HTTP 404. The name `offline` fails every request as a device with no connection
/// would, and `unavailable` answers every one with HTTP 503.
struct StubCatalog: HTTPTransport {
    let names: [String]
    /// Where the named files are, searched in order.
    let directories: [URL]

    init(names: [String], in directories: [URL]) {
        self.names = names
        self.directories = directories
    }

    func get(_ request: HTTPRequest) async throws -> HTTPResponse {
        if names.contains("offline") { throw URLError(.notConnectedToInternet) }
        if names.contains("unavailable") { return HTTPResponse(status: 503, body: Data()) }
        guard let name = names.first(where: Self.answers(request.url)), let data = read(name) else {
            return HTTPResponse(status: 404, body: Data())
        }
        return HTTPResponse(status: 200, body: data)
    }

    /// Whether the file `name` holds the response to a request for `url`.
    private static func answers(_ url: URL) -> (String) -> Bool {
        let isPicture: (String) -> Bool = { $0.hasSuffix(".png") || $0.hasSuffix(".jpg") }
        switch (url.host(), url.path()) {
        case ("openlibrary.org", let path) where path.hasPrefix("/works/"): return { $0 == "openlibrary-work.json" }
        case ("openlibrary.org", _):
            let other = url.query()?.contains("isbn=") == true ? "openlibrary-search-" : "openlibrary-isbn-"
            return { $0.hasPrefix("openlibrary-") && !$0.hasPrefix(other) && $0 != "openlibrary-work.json" }
        case ("api.openbd.jp", _): return { $0.hasPrefix("openbd-") }
        case ("covers.openlibrary.org", _), ("cover.openbd.jp", _): return isPicture
        default: return { _ in false }
        }
    }

    private func read(_ name: String) -> Data? {
        directories.lazy.compactMap { try? Data(contentsOf: $0.appending(path: name)) }.first
    }
}
