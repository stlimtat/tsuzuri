@testable import BookLookup
import Foundation
import Synchronization
import Testing

/// The transport the app uses: an ephemeral URLSession with no cookies and no cache, a 15 s timeout, and a
/// User-Agent that names the app and, when the build gives one, a support email. A URLProtocol stub stands in for the
/// network, so nothing leaves the machine.
@Suite(.serialized) struct LiveTransportTests {
    static let url = URL(string: "https://openlibrary.org/search.json?isbn=9780141439518")!

    func transport(supportEmail: String = "") -> URLSessionTransport {
        URLSessionTransport(appVersion: "1.2", supportEmail: supportEmail, protocolClasses: [StubProtocol.self])
    }

    @Test(arguments: [
        ("help@example.com", "Tsuzuri/1.2 (help@example.com)"),
        (" help@example.com\n", "Tsuzuri/1.2 (help@example.com)"),
        ("", "Tsuzuri/1.2"),
        ("  ", "Tsuzuri/1.2"),
    ])
    func theUserAgentNamesTheAppAndTheSupportEmailWhenThereIsOne(_ email: String, _ userAgent: String) async throws {
        let sent = try await StubProtocol.serving { _ in (200, [:], Data()) } while: {
            _ = try await transport(supportEmail: email).get(HTTPRequest(url: Self.url, maxBodyBytes: 100))
        }
        #expect(sent.map { $0.value(forHTTPHeaderField: "User-Agent") } == [userAgent])
    }

    @Test func theAppReadsItsVersionAndSupportEmailFromInfoPlist() {
        let info: [String: Any] = [
            "CFBundleShortVersionString": "2.0", URLSessionTransport.supportEmailKey: "help@example.com",
        ]
        #expect(URLSessionTransport(infoDictionary: info).userAgent == "Tsuzuri/2.0 (help@example.com)")
        // A build that leaves the build setting empty writes an empty string into Info.plist.
        let empty: [String: Any] = ["CFBundleShortVersionString": "2.0", URLSessionTransport.supportEmailKey: ""]
        #expect(URLSessionTransport(infoDictionary: empty).userAgent == "Tsuzuri/2.0")
    }

    /// Read off the session's configuration: URLSession handles cookies and its cache inside its own HTTP loading,
    /// which a URLProtocol stub replaces, so no stubbed exchange could show them.
    @Test func theSessionKeepsNoCookiesCacheOrCredentials() {
        let configuration = transport().session.configuration
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.timeoutIntervalForRequest == 15)
        #expect(configuration.timeoutIntervalForResource == 15)
    }

    @Test func requestsTimeOutAfterFifteenSeconds() async throws {
        let sent = try await StubProtocol.serving { _ in (200, [:], Data()) } while: {
            _ = try await transport().get(HTTPRequest(url: Self.url, maxBodyBytes: 100))
        }
        #expect(sent.map(\.timeoutInterval) == [15])
    }

    @Test func theStatusAndBodyComeBack() async throws {
        var response: HTTPResponse?
        _ = try await StubProtocol.serving { _ in (429, [:], Data("slow down".utf8)) } while: {
            response = try await transport().get(HTTPRequest(url: Self.url, maxBodyBytes: 100))
        }
        #expect(response?.status == 429)
        #expect(response?.body == Data("slow down".utf8))
    }

    /// The caller refuses anything over the limit, so reading past it would only spend memory and data.
    @Test func readingStopsOnceTheBodyPassesTheLimit() async throws {
        let body = Data(repeating: 7, count: 1 << 20)
        var response: HTTPResponse?
        _ = try await StubProtocol.serving { _ in (200, [:], body) } while: {
            response = try await transport().get(HTTPRequest(url: Self.url, maxBodyBytes: 1000))
        }
        let count = try #require(response?.body.count)
        #expect(count > 1000 && count < body.count)
    }

    @Test func goingOfflineReachesTheLookupAsOffline() async throws {
        _ = try await StubProtocol.serving { _ in throw URLError(.notConnectedToInternet) } while: {
            await #expect(throws: LookupError.offline) {
                try await BookLookup(transport: transport()).search(title: "Emma", author: "Austen")
            }
        }
    }
}

/// Serves every request the transport makes from a handler, recording the requests. One handler at a time, so the
/// suite runs serialized.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (status: Int, headers: [String: String], body: Data)

    private static let state = Mutex<(handler: Handler?, requests: [URLRequest])>((nil, []))

    /// Runs `body` with `handler` answering every request, and returns the requests it answered.
    static func serving(
        _ handler: @escaping Handler, while body: () async throws -> Void
    ) async throws -> [URLRequest] {
        state.withLock { $0 = (handler, []) }
        defer { state.withLock { $0 = (nil, []) } }
        try await body()
        return state.withLock { $0.requests }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.state.withLock { state in
            state.requests.append(request)
            return state.handler
        }
        do {
            guard let handler else { throw URLError(.unsupportedURL) }
            let (status, headers, body) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
