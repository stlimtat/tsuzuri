import BookLookup
import EPUBCore
import Foundation
import Testing

/// Candidates parsed from recorded catalog responses: the fields each catalog fills, no match, malformed JSON and
/// HTTP 429 and 5xx answers, and duplicate editions.
@Suite struct CandidateTests {
    typealias Author = BookMetadata.Author
    typealias Contributor = BookMetadata.Contributor
    typealias Identifier = BookMetadata.Identifier
    static let openBD = FakeTransport.openBD
    static let openLibrary = FakeTransport.openLibrary

    @Test func openBDFillsTheBookFromItsONIXRecord() async throws {
        let candidates = try await BookLookup([Self.openBD: .fixture("openbd-hit")])
            .lookup(isbn: ISBN("9784334751364")!).candidates
        try #require(candidates.count == 1)
        var metadata = candidates[0].metadata
        let description = try #require(metadata.description)
        metadata.description = nil
        #expect(metadata == BookMetadata(
            title: "変身 掟の前で : 他2編",
            sortTitle: "ヘンシン",
            authors: [Author(name: "Franz Kafka", fileAs: "Kafka, Franz"), Author(name: "カフカ フランツ")],
            identifiers: [Identifier(value: "9784334751364", scheme: "ISBN")],
            publisher: "光文社",
            date: "2007-09",
            languages: ["ja"],
            contributors: [Contributor(name: "丘沢 静也", role: MARCRelator(rawValue: "trl"))]))
        #expect(description.hasPrefix("家族の物語を虫の視点で描いた「変身」。"))
        #expect(description.hasSuffix("にもとづいた翻訳で贈る。"))
        #expect(candidates[0].catalog == .openBD)
        #expect(candidates[0].coverURL == URL(string: "https://cover.openbd.jp/9784334751364.jpg"))
        #expect(candidates[0].year == 2007)
    }

    /// Library-catalogue records give names inverted with life dates and no roles, and no cover or description.
    @Test func openBDLibraryCatalogueNamesReadInDisplayOrder() async throws {
        let candidates = try await BookLookup([Self.openBD: .fixture("openbd-hit-sparse")])
            .lookup(isbn: ISBN("9784003101117")!).candidates
        try #require(candidates.count == 1)
        #expect(candidates[0].metadata == BookMetadata(
            title: "こころ",
            sortTitle: "ココロ",
            authors: [Author(name: "夏目漱石", fileAs: "ナツメ, ソウセキ")],
            identifiers: [Identifier(value: "9784003101117", scheme: "ISBN")],
            publisher: "岩波書店",
            date: "1989-05"))
        #expect(candidates[0].coverURL == nil)
        #expect(candidates[0].year == 1989)
    }

    @Test func openLibraryFillsTheBookFromTheMatchingEditionAndItsWork() async throws {
        let candidates = try await BookLookup([
            Self.openLibrary: .fixture("openlibrary-isbn-hit"),
            FakeTransport.openLibraryWorks: .fixture("openlibrary-work"),
        ]).lookup(isbn: ISBN("9780141439518")!).candidates
        try #require(candidates.count == 1)
        var metadata = candidates[0].metadata
        #expect(metadata.description?.hasPrefix("Pride and Prejudice is an 1813 novel of manners") == true)
        metadata.description = nil
        #expect(metadata == BookMetadata(
            title: "Pride and Prejudice",
            authors: [Author(name: "Jane Austen")],
            identifiers: [Identifier(value: "9780141439518", scheme: "ISBN")],
            publisher: "Penguin Books",
            date: "2003",
            languages: ["en"],
            subjects: [
                "Fiction, Romance, Historical, Regency", "British and Irish fiction (fictional works by one author)",
                "Brothers and sisters", "Courtship", "Drama", "English fiction", "English literature", "Families",
                "Family", "Family life", "Fiction Classics", "History", "Interpersonal relations", "Literary Fiction",
                "Love stories", "manners", "Manners and customs", "Sisters", "Social classes",
                "Social life and customs",
            ]))
        #expect(candidates[0].catalog == .openLibrary)
        #expect(candidates[0].coverURL?.absoluteString
            == "https://covers.openlibrary.org/b/id/15261362-L.jpg?default=false")
        #expect(candidates[0].year == 2003)
    }

    @Test func aJapaneseBookFromOpenLibraryKeepsItsJapaneseLanguage() async throws {
        let lookup = BookLookup([
            Self.openBD: .fixture("openbd-no-match"), Self.openLibrary: .fixture("openlibrary-isbn-japanese-hit"),
        ])
        let candidates = try await lookup.lookup(isbn: ISBN("9784101010137")!).candidates
        try #require(candidates.count == 1)
        #expect(candidates[0].metadata.title == "Kokoro.")
        #expect(candidates[0].metadata.authors.first == Author(name: "夏目漱石"))
        #expect(candidates[0].metadata.languages == ["ja"])
        #expect(candidates[0].coverURL == nil)
    }

    @Test func aSearchReturnsOneCandidatePerMatchingEdition() async throws {
        let candidates = try await BookLookup([Self.openLibrary: .fixture("openlibrary-search-hit")])
            .search(title: "Pride and Prejudice", author: "Austen")
        #expect(candidates.count == 20)
        #expect(candidates.allSatisfy { $0.catalog == .openLibrary && $0.metadata.cover == nil })

        let adaptation = candidates[3]
        #expect(adaptation.metadata.title == "Pride and Prejudice")
        #expect(adaptation.metadata.identifiers == [Identifier(value: "9780883017586", scheme: "ISBN")])
        #expect(adaptation.metadata.publisher == "Academic Industries")
        #expect(adaptation.metadata.date == "1984")
        #expect(adaptation.year == 1984)
        #expect(adaptation.coverURL == URL(string: "https://covers.openlibrary.org/b/id/8094315-L.jpg?default=false"))

        // An edition dated "xxxx", without an ISBN.
        #expect(candidates[0].metadata.identifiers.isEmpty)
        #expect(candidates[0].year == nil && candidates[0].metadata.date == nil)
        // Dated "1893?".
        #expect(candidates[8].year == 1893)
        // Without a cover.
        #expect(candidates[9].coverURL == nil)
        // Several authors, in the catalog's order.
        #expect(candidates[16].metadata.authors.map(\.name)
            == ["Jane Austen", "George Saintsbury", "Hugh Thomson", "Daphne Priaulx"])
    }

    /// The same edition can sit under two Open Library works, listed by its ISBN-10 in one and its ISBN-13 in the
    /// other. Editions without an ISBN can't be told apart that way and are all kept.
    @Test func searchResultsAreDeduplicatedByISBN13() async throws {
        let candidates = try await BookLookup([Self.openLibrary: .fixture("openlibrary-search-duplicates")])
            .search(title: "Pride and Prejudice", author: "Austen")
        #expect(candidates.map(\.metadata.publisher) == ["Penguin Books", "Roberts Brothers", "T. Nelson & Sons"])
        #expect(candidates[0].metadata.identifiers == [Identifier(value: "9780141439518", scheme: "ISBN")])
    }

    @Test(arguments: [
        (Self.openLibrary, "openlibrary-isbn-no-match", "9780999999998"),
        (Self.openLibrary, "openlibrary-search-no-match", nil),
    ])
    func noMatch(_ host: String, _ fixture: String, _ isbn: String?) async {
        let lookup = BookLookup([host: .fixture(fixture)])
        await #expect(throws: LookupError.noMatch) {
            if let isbn { _ = try await lookup.lookup(isbn: ISBN(isbn)!) } else {
                _ = try await lookup.search(title: "Zzyzx Qwvx Plmko", author: "Nobody Atall")
            }
        }
    }

    @Test(arguments: [
        FakeTransport.Reply.fixture("openlibrary-malformed"),
        .body(Data("[]".utf8)),
        .body(Data("{\"docs\": \"none\"}".utf8)),
        .body(Data("<html><body>Service unavailable</body></html>".utf8)),
    ])
    func aResponseThatIsNotTheCatalogsJSONIsMalformed(_ reply: FakeTransport.Reply) async {
        let lookup = BookLookup([Self.openLibrary: reply])
        await #expect(throws: LookupError.malformedResponse(.openLibrary)) {
            try await lookup.lookup(isbn: ISBN("9780141439518")!)
        }
    }

    @Test(arguments: [FakeTransport.Reply.fixture("openbd-malformed"), .body(Data("{\"isbn\": null}".utf8))])
    func anOpenBDResponseThatIsNotItsJSONIsMalformed(_ reply: FakeTransport.Reply) async {
        let lookup = BookLookup([Self.openBD: reply, Self.openLibrary: .fixture("openlibrary-isbn-no-match")])
        await #expect(throws: LookupError.malformedResponse(.openBD)) {
            try await lookup.lookup(isbn: ISBN("9784334751364")!)
        }
    }

    @Test func aResponseOverTwoMegabytesIsRefusedEvenIfItParses() async throws {
        let padded = try CatalogFixtures.data("openlibrary-isbn-hit") + Data(repeating: 0x20, count: 2 << 20)
        let lookup = BookLookup([Self.openLibrary: .body(padded)])
        await #expect(throws: LookupError.malformedResponse(.openLibrary)) {
            try await lookup.lookup(isbn: ISBN("9780141439518")!)
        }
    }

    @Test(arguments: [
        (429, LookupError.rateLimited(.openLibrary)),
        (500, .catalogUnavailable(.openLibrary)),
        (502, .catalogUnavailable(.openLibrary)),
        (503, .catalogUnavailable(.openLibrary)),
        (404, .catalogUnavailable(.openLibrary)),
    ])
    func httpFailures(_ status: Int, _ error: LookupError) async {
        let lookup = BookLookup([Self.openLibrary: .status(status)])
        await #expect(throws: error) { try await lookup.search(title: "Pride and Prejudice", author: "Austen") }
    }
}
