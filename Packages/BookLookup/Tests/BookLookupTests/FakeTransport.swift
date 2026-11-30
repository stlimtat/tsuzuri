import BookLookup
import Foundation
import Synchronization
import Testing

/// The catalog responses in `Fixtures/catalog` (see its README).
enum CatalogFixtures {
    static let directory = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../Fixtures/catalog").standardizedFileURL

    static func data(_ name: String) throws -> Data { try Data(contentsOf: directory.appending(path: "\(name).json")) }
}

/// Answers each request from a canned reply, and keeps every request it was sent so a test can see which catalogs were
/// asked and what left the device. A reply's key is a host, or a host and the start of a path; the longest key that
/// starts the request's host and path chooses the reply.
final class FakeTransport: HTTPTransport {
    enum Reply: Sendable {
        case fixture(String)
        case status(Int)
        case body(Data)
        case failure(URLError.Code)
    }

    static let openLibrary = "openlibrary.org"
    static let openBD = "api.openbd.jp"
    static let openLibraryCovers = "covers.openlibrary.org"
    static let openBDCovers = "cover.openbd.jp"
    /// Open Library's work records, where an ISBN lookup reads the description.
    static let openLibraryWorks = "openlibrary.org/works/"

    private let replies: [String: Reply]
    private let sent = Mutex<[HTTPRequest]>([])

    init(_ replies: [String: Reply]) { self.replies = replies }

    var requests: [HTTPRequest] { sent.withLock { $0 } }
    var hosts: [String] { requests.compactMap { $0.url.host() } }

    func get(_ request: HTTPRequest) async throws -> HTTPResponse {
        sent.withLock { $0.append(request) }
        let target = (request.url.host() ?? "") + request.url.path()
        guard let key = replies.keys.filter({ target.hasPrefix($0) }).max(by: { $0.count < $1.count }),
              let reply = replies[key] else {
            Issue.record("Unexpected request to \(request.url)")
            throw URLError(.cannotFindHost)
        }
        switch reply {
        case .fixture(let name): return HTTPResponse(status: 200, body: try CatalogFixtures.data(name))
        case .status(let status): return HTTPResponse(status: status, body: Data())
        case .body(let body): return HTTPResponse(status: 200, body: body)
        case .failure(let code): throw URLError(code)
        }
    }
}

extension BookLookup {
    init(_ replies: [String: FakeTransport.Reply]) { self.init(transport: FakeTransport(replies)) }
}
