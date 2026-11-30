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

/// Answers each request from a canned reply chosen by the request's host, and keeps every request it was sent so a
/// test can see which catalogs were asked and what left the device.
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

    private let replies: [String: Reply]
    private let sent = Mutex<[HTTPRequest]>([])

    init(_ replies: [String: Reply]) { self.replies = replies }

    var requests: [HTTPRequest] { sent.withLock { $0 } }
    var hosts: [String] { requests.compactMap { $0.url.host() } }

    func get(_ request: HTTPRequest) async throws -> HTTPResponse {
        sent.withLock { $0.append(request) }
        guard let host = request.url.host(), let reply = replies[host] else {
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
