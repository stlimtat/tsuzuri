import Foundation

/// How BookLookup reaches the catalogs: `URLSessionTransport` in the app, a stub serving recorded responses in tests.
public protocol HTTPTransport: Sendable {
    /// Sends a GET request. Any HTTP status is a response; failing to get one throws, as a `URLError` when the cause is
    /// the network. Reading may stop once the body passes `request.maxBodyBytes`, since BookLookup refuses it then.
    func get(_ request: HTTPRequest) async throws -> HTTPResponse
}

public struct HTTPRequest: Sendable, Hashable {
    public let url: URL
    /// The largest body BookLookup accepts in reply.
    public let maxBodyBytes: Int

    public init(url: URL, maxBodyBytes: Int) { self.url = url; self.maxBodyBytes = maxBodyBytes }
}

public struct HTTPResponse: Sendable, Hashable {
    public let status: Int
    public let body: Data

    public init(status: Int, body: Data) { self.status = status; self.body = body }
}
