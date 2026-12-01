import BookLookup
import EPUBCore
import Foundation
import Testing

/// Open Library's search API carries no description, so an ISBN lookup it answers reads the description from the
/// work record in one more request. Losing that request loses only the description, and a search never makes it.
@Suite struct DescriptionTests {
    typealias Reply = FakeTransport.Reply
    static let openLibrary = FakeTransport.openLibrary
    static let works = FakeTransport.openLibraryWorks
    let prideAndPrejudice = ISBN("9780141439518")!

    func lookup(work: Reply) async throws -> (MetadataCandidate, FakeTransport) {
        let transport = FakeTransport([Self.openLibrary: .fixture("openlibrary-isbn-hit"), Self.works: work])
        let candidates = try await BookLookup(transport: transport).lookup(isbn: prideAndPrejudice).candidates
        try #require(candidates.count == 1)
        return (candidates[0], transport)
    }

    @Test func anISBNLookupTakesTheDescriptionFromTheWorkRecord() async throws {
        let (candidate, transport) = try await lookup(work: .fixture("openlibrary-work"))
        let description = try #require(candidate.metadata.description)
        #expect(description.hasPrefix("Pride and Prejudice is an 1813 novel of manners written by Jane Austen."))
        #expect(description.contains("actual goodness.\n\nMr. Bennet, owner of the Longbourn estate"))
        #expect(description.hasSuffix("which is a motivation that drives the plot."))
        #expect(!description.contains("\r"))
        // One more request, for the work the search result names, with nothing from the user in it.
        #expect(transport.requests.count == 2)
        #expect(transport.requests.last?.url.absoluteString == "https://openlibrary.org/works/OL66554W.json")
    }

    @Test func aDescriptionGivenAsAStringIsMadePlainText() async throws {
        let work = Data(#"{"description": "<p>A <b>novel</b> of manners &amp; money.</p><p>Second part.</p>"}"#.utf8)
        let (candidate, _) = try await lookup(work: .body(work))
        #expect(candidate.metadata.description == "A novel of manners & money.\n\nSecond part.")
    }

    @Test(arguments: [
        Reply.status(500), .status(429), .status(404), .failure(.timedOut), .failure(.notConnectedToInternet),
        .fixture("openlibrary-malformed"), .body(Data("[]".utf8)), .body(Data(#"{"key": "/works/OL66554W"}"#.utf8)),
    ])
    func whenTheDescriptionIsNotThereTheCandidateStillComesBack(_ work: Reply) async throws {
        let (candidate, transport) = try await lookup(work: work)
        #expect(candidate.metadata.description == nil)
        #expect(candidate.metadata.title == "Pride and Prejudice")
        #expect(candidate.metadata.identifiers == [BookMetadata.Identifier(value: "9780141439518", scheme: "ISBN")])
        #expect(transport.requests.count == 2)
    }

    @Test func aSearchFetchesNoDescriptions() async throws {
        let transport = FakeTransport([Self.openLibrary: .fixture("openlibrary-search-hit")])
        let candidates = try await BookLookup(transport: transport)
            .search(title: "Pride and Prejudice", author: "Austen")
        #expect(transport.requests.count == 1)
        #expect(candidates.allSatisfy { $0.metadata.description == nil })
    }

    /// The work key comes from the response, so only a key shaped like one names a record to fetch.
    @Test(arguments: ["/authors/OL21594A", "/works/OL1W/../../admin", "https://tracker.example/w.json", ""])
    func aKeyThatIsNotAWorkKeyFetchesNothing(_ key: String) async throws {
        let search = try JSONSerialization.data(withJSONObject: [
            "docs": [["key": key, "title": "Emma", "editions": ["docs": [["isbn": ["9780141439518"]]]]]],
        ])
        let transport = FakeTransport([Self.openLibrary: .body(search)])
        let candidates = try await BookLookup(transport: transport).lookup(isbn: prideAndPrejudice).candidates
        #expect(candidates.map(\.metadata.title) == ["Emma"])
        #expect(transport.requests.count == 1)
    }
}
