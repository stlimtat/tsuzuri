import BookLookup
import Foundation
import Testing

/// The catalog a UI test launch answers lookups from: the recorded responses it names, matched to each request by
/// the catalog and the kind of request.
@Suite struct StubCatalogTests {
    static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Fixtures/catalog")
    static let page = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Fixtures/golden/pages/p01-vertical-grid.png")

    private func catalog(_ names: String...) -> StubCatalog {
        StubCatalog(names: names, in: [Self.fixtures, Self.page.deletingLastPathComponent()])
    }

    private func get(_ url: String, from catalog: StubCatalog) async throws -> HTTPResponse {
        try await catalog.get(HTTPRequest(url: URL(string: url)!, maxBodyBytes: 1 << 20))
    }

    @Test func anOpenLibrarySearchGetsTheOpenLibraryResponseNamed() async throws {
        let response = try await get("https://openlibrary.org/search.json?isbn=9780141439518",
                                     from: catalog("openbd-hit.json", "openlibrary-isbn-hit.json", "openlibrary-work.json"))

        #expect(response.status == 200)
        #expect(response.body == (try Data(contentsOf: Self.fixtures.appending(path: "openlibrary-isbn-hit.json"))))
    }

    @Test func anISBNLookupAndANameSearchEachGetTheirOwnResponse() async throws {
        let catalog = catalog("openlibrary-isbn-no-match.json", "openlibrary-search-hit.json")
        let byISBN = try await get("https://openlibrary.org/search.json?isbn=9781861972712", from: catalog)
        let byName = try await get("https://openlibrary.org/search.json?title=Pride&author=Austen", from: catalog)

        #expect(byISBN.body == (try Data(contentsOf: Self.fixtures.appending(path: "openlibrary-isbn-no-match.json"))))
        #expect(byName.body == (try Data(contentsOf: Self.fixtures.appending(path: "openlibrary-search-hit.json"))))
    }

    @Test func aWorkRecordGetsTheWorkResponse() async throws {
        let response = try await get("https://openlibrary.org/works/OL66554W.json",
                                     from: catalog("openlibrary-isbn-hit.json", "openlibrary-work.json"))

        #expect(response.body == (try Data(contentsOf: Self.fixtures.appending(path: "openlibrary-work.json"))))
    }

    @Test func openBDGetsTheOpenBDResponse() async throws {
        let response = try await get("https://api.openbd.jp/v1/get?isbn=9784334751364",
                                     from: catalog("openlibrary-isbn-hit.json", "openbd-hit.json"))

        #expect(response.body == (try Data(contentsOf: Self.fixtures.appending(path: "openbd-hit.json"))))
    }

    @Test func aCoverGetsThePictureNamed() async throws {
        let response = try await get("https://covers.openlibrary.org/b/id/1-L.jpg?default=false",
                                     from: catalog("openlibrary-isbn-hit.json", "p01-vertical-grid.png"))

        #expect(response.body == (try Data(contentsOf: Self.page)))
    }

    @Test(arguments: ["https://openlibrary.org/search.json?isbn=1", "https://covers.openlibrary.org/b/id/1-L.jpg",
                      "https://api.openbd.jp/v1/get?isbn=1", "https://example.com/"])
    func aRequestWithNoResponseNamedIsNotFound(_ url: String) async throws {
        #expect(try await get(url, from: catalog()).status == 404)
    }

    @Test func offlineFailsEveryRequestAsTheNetworkWould() async {
        await #expect(throws: URLError(.notConnectedToInternet)) {
            try await get("https://openlibrary.org/search.json?isbn=1", from: catalog("offline"))
        }
    }

    @Test func unavailableAnswersEveryRequestWithAServerError() async throws {
        #expect(try await get("https://openlibrary.org/search.json?isbn=1", from: catalog("unavailable")).status == 503)
    }

    @Test func bookLookupFindsTheRecordedBook() async throws {
        let lookup = BookLookup(transport: catalog("openlibrary-isbn-hit.json", "openlibrary-work.json"))

        let result = try await lookup.lookup(isbn: #require(ISBN("9781861972712")))

        #expect(result.candidates.first?.metadata.title == "Pride and Prejudice")
        #expect(result.candidates.first?.metadata.description?.isEmpty == false)
    }
}
