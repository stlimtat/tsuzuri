import BookLookup
import Foundation
import Testing

/// Which catalog answers a query. A Japanese ISBN goes to openBD first and falls back to Open Library only when openBD
/// has no match or fails; every other ISBN, and every title and author search, goes to Open Library alone. Only the
/// ISBN, title or author leaves the device.
@Suite struct RoutingTests {
    typealias Reply = FakeTransport.Reply
    static let openBD = FakeTransport.openBD
    static let openLibrary = FakeTransport.openLibrary

    /// In openBD (`openbd-hit`).
    let kafka = ISBN("9784334751364")!
    /// Japanese, and in Open Library (`openlibrary-isbn-japanese-hit`).
    let kokoro = ISBN("9784101010137")!
    let prideAndPrejudice = ISBN("9780141439518")!

    @Test func aJapaneseISBNOpenBDKnowsIsAnsweredByOpenBDAlone() async throws {
        let transport = FakeTransport([Self.openBD: .fixture("openbd-hit")])
        let result = try await BookLookup(transport: transport).lookup(isbn: kafka)
        #expect(result.candidates.map(\.catalog) == [.openBD])
        #expect(result.warning == nil)
        #expect(transport.hosts == [Self.openBD])
    }

    @Test func aJapaneseISBNOpenBDDoesNotKnowFallsBackToOpenLibraryWithoutAWarning() async throws {
        let transport = FakeTransport([
            Self.openBD: .fixture("openbd-no-match"), Self.openLibrary: .fixture("openlibrary-isbn-japanese-hit"),
        ])
        let result = try await BookLookup(transport: transport).lookup(isbn: kokoro)
        #expect(result.candidates.map(\.catalog) == [.openLibrary])
        #expect(result.warning == nil)
        // The second Open Library request reads the work's description.
        #expect(transport.hosts == [Self.openBD, Self.openLibrary, Self.openLibrary])
    }

    @Test(arguments: [
        Reply.status(429), .status(500), .status(503), .status(404), .fixture("openbd-malformed"),
        .failure(.timedOut), .failure(.cannotConnectToHost), .failure(.secureConnectionFailed),
    ])
    func whenOpenBDFailsOpenLibraryAnswersWithAWarningNamingOpenBD(_ failure: Reply) async throws {
        let transport = FakeTransport([
            Self.openBD: failure, Self.openLibrary: .fixture("openlibrary-isbn-japanese-hit"),
        ])
        let result = try await BookLookup(transport: transport).lookup(isbn: kokoro)
        #expect(result.candidates.map(\.catalog) == [.openLibrary])
        #expect(result.warning == .catalogFailed(.openBD))
    }

    /// A retry might still find the book in openBD, so the failure says more than "no match" would.
    @Test(arguments: [
        (Reply.status(429), LookupError.rateLimited(.openBD)),
        (.status(502), .catalogUnavailable(.openBD)),
        (.fixture("openbd-malformed"), .malformedResponse(.openBD)),
    ])
    func whenOpenBDFailsAndOpenLibraryHasNoMatchTheOpenBDFailureIsThrown(_ failure: Reply, _ error: LookupError) async {
        let lookup = BookLookup([Self.openBD: failure, Self.openLibrary: .fixture("openlibrary-isbn-no-match")])
        await #expect(throws: error) { try await lookup.lookup(isbn: kokoro) }
    }

    @Test func whenOpenBDHasNoMatchAndOpenLibraryFailsTheOpenLibraryFailureIsThrown() async {
        let lookup = BookLookup([Self.openBD: .fixture("openbd-no-match"), Self.openLibrary: .status(500)])
        await #expect(throws: LookupError.catalogUnavailable(.openLibrary)) { try await lookup.lookup(isbn: kokoro) }
    }

    @Test func noMatchInEitherCatalogIsNoMatch() async {
        let lookup = BookLookup([
            Self.openBD: .fixture("openbd-no-match"), Self.openLibrary: .fixture("openlibrary-isbn-no-match"),
        ])
        await #expect(throws: LookupError.noMatch) { try await lookup.lookup(isbn: kokoro) }
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed])
    func offlineStopsAtTheFirstCatalog(_ code: URLError.Code) async {
        let transport = FakeTransport([Self.openBD: .failure(code), Self.openLibrary: .fixture("openlibrary-isbn-hit")])
        await #expect(throws: LookupError.offline) { try await BookLookup(transport: transport).lookup(isbn: kokoro) }
        #expect(transport.hosts == [Self.openBD])
    }

    @Test(arguments: ["9780141439518", "9791090636071"])
    func otherISBNsGoToOpenLibraryAlone(_ isbn: String) async throws {
        let transport = FakeTransport([Self.openLibrary: .fixture("openlibrary-isbn-hit")])
        _ = try? await BookLookup(transport: transport).lookup(isbn: ISBN(isbn)!)
        #expect(Set(transport.hosts) == [Self.openLibrary])
    }

    @Test func searchesGoToOpenLibraryAloneEvenForJapaneseTitles() async throws {
        let transport = FakeTransport([Self.openLibrary: .fixture("openlibrary-search-hit")])
        _ = try await BookLookup(transport: transport).search(title: "こころ", author: "夏目漱石")
        #expect(transport.hosts == [Self.openLibrary])
    }

    @Test func onlyTheISBNLeavesTheDevice() async throws {
        let transport = FakeTransport([
            Self.openBD: .fixture("openbd-no-match"), Self.openLibrary: .fixture("openlibrary-isbn-no-match"),
        ])
        _ = try? await BookLookup(transport: transport).lookup(isbn: ISBN("4-10-101013-7")!)
        #expect(transport.requests.map(Self.query) == [["isbn": "9784101010137"], ["isbn": "9784101010137"]])
        #expect(transport.requests.allSatisfy { $0.url.scheme == "https" })
    }

    @Test func onlyTheTitleAndAuthorLeaveTheDevice() async throws {
        let transport = FakeTransport([Self.openLibrary: .fixture("openlibrary-search-hit")])
        _ = try await BookLookup(transport: transport).search(title: "C++ & You", author: " Jane Austen ")
        let request = try #require(transport.requests.first)
        #expect(Self.query(request) == ["title": "C++ & You", "author": "Jane Austen"])
        // A literal + would reach Open Library as a space.
        #expect(request.url.query(percentEncoded: true)?.contains("C%2B%2B") == true)
    }

    @Test func aSearchWithoutTheAuthorSendsTheTitleAlone() async throws {
        let transport = FakeTransport([Self.openLibrary: .fixture("openlibrary-search-hit")])
        _ = try await BookLookup(transport: transport).search(title: "Pride and Prejudice", author: "")
        #expect(transport.requests.map(Self.query) == [["title": "Pride and Prejudice"]])
    }

    @Test func anEmptySearchAsksNoCatalog() async {
        let transport = FakeTransport([:])
        await #expect(throws: LookupError.noMatch) {
            try await BookLookup(transport: transport).search(title: "  ", author: "")
        }
        #expect(transport.requests.isEmpty)
    }

    /// The request's query items other than the fixed ones that shape the catalog's reply.
    static func query(_ request: HTTPRequest) -> [String: String] {
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = items.filter { !["fields", "limit"].contains($0.name) }.map { ($0.name, $0.value ?? "") }
        return Dictionary(query) { first, _ in first }
    }
}
