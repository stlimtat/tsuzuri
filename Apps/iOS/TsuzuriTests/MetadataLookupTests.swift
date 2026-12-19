import BookLookup
import ContentEditor
import EPUBCore
import Foundation
import Testing

/// Find metadata: the query, the candidates it finds, and the review that takes some of a candidate's fields.
@MainActor @Suite struct MetadataLookupTests {
    private func lookup(_ names: String...) -> BookLookup {
        BookLookup(transport: StubCatalog(
            names: names, in: [StubCatalogTests.fixtures, StubCatalogTests.page.deletingLastPathComponent()]))
    }

    private let book = BookMetadata(
        title: "The Sign of the Four", authors: [.init(name: "Arthur Conan Doyle"), .init(name: "A. N. Other")],
        identifiers: [.init(value: "urn:uuid:5c0e"), .init(value: "urn:isbn:978-1-86197-271-2", scheme: "ISBN")],
        publisher: "Spencer Blackett", languages: ["en"])

    /// A transport that answers nothing until its task is cancelled.
    private struct Unanswered: HTTPTransport {
        func get(_ request: HTTPRequest) async throws -> HTTPResponse {
            try await Task.sleep(for: .seconds(600))
            throw URLError(.timedOut)
        }
    }

    /// Fails its first request as a dropped connection, then answers as `transport` does.
    private final class FailsFirst: HTTPTransport, @unchecked Sendable {
        private let transport: any HTTPTransport
        private let lock = NSLock()
        private var failed = false
        init(_ transport: any HTTPTransport) { self.transport = transport }

        func get(_ request: HTTPRequest) async throws -> HTTPResponse {
            let fails = lock.withLock { defer { failed = true }; return !failed }
            if fails { throw URLError(.networkConnectionLost) }
            return try await transport.get(request)
        }
    }

    /// Answers its first request with `first`, then as `transport` does.
    private final class AnswersFirst: HTTPTransport, @unchecked Sendable {
        private let first: HTTPResponse
        private let transport: any HTTPTransport
        private let lock = NSLock()
        private var answered = false
        init(_ first: HTTPResponse, then transport: any HTTPTransport) { self.first = first; self.transport = transport }

        func get(_ request: HTTPRequest) async throws -> HTTPResponse {
            let isFirst = lock.withLock { defer { answered = true }; return !answered }
            return isFirst ? first : try await transport.get(request)
        }
    }

    // MARK: The query

    @Test func theQueryStartsFromTheBooksISBNNameAndFirstAuthor() {
        let finder = MetadataFinder(lookup: lookup(), metadata: book)

        #expect(finder.isbnText == "978-1-86197-271-2")
        #expect(finder.title == "The Sign of the Four")
        #expect(finder.author == "Arthur Conan Doyle")
    }

    @Test func aBookWithoutAnISBNStartsWithAnEmptyOne() {
        let finder = MetadataFinder(lookup: lookup(), metadata: BookMetadata(identifiers: [.init(value: "urn:uuid:1")]))

        #expect(finder.isbnText == "")
        #expect(finder.isbnCheck == .blank && !finder.canFindByISBN)
    }

    @Test(arguments: [("978-0-14-143951-8", MetadataFinder.ISBNCheck.valid), ("0141439513", .valid),
                      ("9780141439519", .invalid), ("97801414", .invalid), ("  ", .blank)])
    func aTypedISBNIsCheckedAsItIsTyped(_ text: String, _ check: MetadataFinder.ISBNCheck) {
        let finder = MetadataFinder(lookup: lookup(), metadata: BookMetadata())
        finder.isbnText = text

        #expect(finder.isbnCheck == check)
        #expect(finder.canFindByISBN == (check == .valid))
    }

    @Test func searchingNeedsANameOrAnAuthor() {
        let finder = MetadataFinder(lookup: lookup(), metadata: BookMetadata())
        #expect(!finder.canSearch)
        finder.author = "Austen"
        #expect(finder.canSearch)
    }

    // MARK: Finding

    @Test func findingByISBNListsTheCandidates() async throws {
        let finder = MetadataFinder(lookup: lookup("openlibrary-isbn-hit.json", "openlibrary-work.json"), metadata: book)

        await finder.findByISBN()

        guard case .found(let candidates, nil, byName: false) = finder.phase else { Issue.record("\(finder.phase)"); return }
        #expect(candidates.first?.metadata.title == "Pride and Prejudice")
    }

    @Test func searchingByNameAndAuthorListsTheCandidates() async throws {
        let finder = MetadataFinder(lookup: lookup("openlibrary-search-hit.json"), metadata: BookMetadata())
        finder.title = "Pride and Prejudice"
        finder.author = "Austen"

        await finder.search()

        guard case .found(let candidates, _, _) = finder.phase else { Issue.record("\(finder.phase)"); return }
        #expect(candidates.count > 1)
    }

    @Test(arguments: [("openlibrary-isbn-no-match.json", LookupError.noMatch), ("offline", .offline),
                      ("unavailable", .catalogUnavailable(.openLibrary))])
    func aFailedLookupSaysWhy(_ catalog: String, _ error: LookupError) async {
        let finder = MetadataFinder(lookup: lookup(catalog), metadata: book)

        await finder.findByISBN()

        #expect(finder.phase == .failed(error))
    }

    @Test func anISBNNoCatalogKnowsFallsBackToTheBooksNameAndAuthor() async {
        let finder = MetadataFinder(lookup: lookup("openlibrary-isbn-no-match.json", "openlibrary-search-hit.json"),
                                    metadata: book)

        await finder.findByISBN()

        guard case .found(let candidates, nil, byName: true) = finder.phase else { Issue.record("\(finder.phase)"); return }
        #expect(candidates.contains { $0.metadata.identifiers.contains { $0.isbnText == "9780883017586" } },
                "Each edition found by name brings its own ISBN")
    }

    @Test func anISBNNoCatalogKnowsIsNoMatchWhenTheNameFindsNothingEither() async {
        let finder = MetadataFinder(lookup: lookup("openlibrary-isbn-no-match.json", "openlibrary-search-no-match.json"),
                                    metadata: book)

        await finder.findByISBN()

        #expect(finder.phase == .failed(.noMatch))
    }

    @Test func anISBNNoCatalogKnowsIsNoMatchWithoutANameToFallBackOn() async {
        let finder = MetadataFinder(lookup: lookup("openlibrary-isbn-no-match.json", "openlibrary-search-hit.json"),
                                    metadata: book)
        finder.title = ""
        finder.author = " "

        await finder.findByISBN()

        #expect(finder.phase == .failed(.noMatch))
    }

    @Test func aCancelledLookupGoesBackToWhereItStarted() async {
        let finder = MetadataFinder(lookup: BookLookup(transport: Unanswered()), metadata: book)
        let finding = Task { await finder.findByISBN() }
        while finder.phase != .searching { await Task.yield() }

        finding.cancel()
        await finding.value

        #expect(finder.phase == .idle)
    }

    @Test func aJapaneseISBNThatOpenBDFailsComesFromOpenLibraryWithAWarning() async {
        let finder = MetadataFinder(lookup: lookup("openlibrary-isbn-japanese-hit.json"), metadata: BookMetadata())
        finder.isbnText = "9784101010137"

        await finder.findByISBN()

        guard case .found(let candidates, .catalogFailed(.openBD)?, _) = finder.phase else {
            Issue.record("\(finder.phase)"); return
        }
        #expect(candidates.first?.metadata.title == "Kokoro.")
    }

    @Test func openingWithAValidISBNFindsByItAtOnce() async {
        let finder = MetadataFinder(lookup: lookup("openlibrary-isbn-hit.json", "openlibrary-work.json"), metadata: book)

        await finder.start()

        guard case .found = finder.phase else { Issue.record("\(finder.phase)"); return }
    }

    @Test func openingWithoutAValidISBNWaitsForTheUser() async {
        let finder = MetadataFinder(lookup: lookup("openlibrary-isbn-hit.json"), metadata: BookMetadata(title: "Kokoro"))

        await finder.start()

        #expect(finder.phase == .idle)
    }

    @Test(arguments: [
        (LookupError.noMatch, "No Match", "No catalog knows this ISBN, name or author. Check what you typed, or search another way."),
        (.offline, "You’re Offline", "Connect to the internet, then try again."),
        (.catalogUnavailable(.openLibrary), "Open Library Didn’t Answer", "Try again later."),
        (.malformedResponse(.openBD), "openBD Didn’t Answer", "Try again later."),
        (.rateLimited(.openLibrary), "Open Library Is Busy", "Wait a minute, then try again."),
    ])
    func eachFailureSaysWhatHappenedAndWhatToTry(_ error: LookupError, _ headline: String, _ explanation: String) {
        #expect(error.headline == headline)
        #expect(error.explanation == explanation)
    }

    @Test func aCoverThatCouldNotBeFetchedIsTriedAgain() async throws {
        let transport = FailsFirst(StubCatalog(names: ["p01-vertical-grid.png"], in: [StubCatalogTests.page.deletingLastPathComponent()]))
        let finder = MetadataFinder(lookup: BookLookup(transport: transport), metadata: book)
        let candidate = MetadataCandidate(metadata: BookMetadata(title: "X"), catalog: .openLibrary,
                                          coverURL: URL(string: "https://covers.openlibrary.org/b/id/1-L.jpg"), year: nil)

        #expect(await finder.cover(of: candidate) == nil)
        guard case .image? = await finder.cover(of: candidate) else { Issue.record("No cover the second time"); return }
    }

    @Test func aCoverThatIsNotAPictureIsNotFetchedAgain() async {
        let transport = AnswersFirst(HTTPResponse(status: 200, body: Data("not a picture".utf8)), then: StubCatalog(
            names: ["p01-vertical-grid.png"], in: [StubCatalogTests.page.deletingLastPathComponent()]))
        let finder = MetadataFinder(lookup: BookLookup(transport: transport), metadata: book)
        let candidate = MetadataCandidate(metadata: BookMetadata(title: "X"), catalog: .openLibrary,
                                          coverURL: URL(string: "https://covers.openlibrary.org/b/id/1-L.jpg"), year: nil)

        #expect(await finder.cover(of: candidate) == nil)
        #expect(await finder.cover(of: candidate) == nil, "A cover that isn't a picture would be fetched again")
    }

    @Test func aCandidatesCoverIsFetchedOnceAsJPEG() async throws {
        let finder = MetadataFinder(lookup: lookup("openlibrary-isbn-hit.json", "p01-vertical-grid.png"), metadata: book)
        await finder.findByISBN()
        guard case .found(let candidates, _, _) = finder.phase else { Issue.record("\(finder.phase)"); return }
        let candidate = try #require(candidates.first { $0.coverURL != nil })

        let cover = await finder.cover(of: candidate)

        guard case .image(_, let mediaType)? = cover else { Issue.record("\(String(describing: cover))"); return }
        #expect(mediaType == "image/jpeg")
        #expect(await finder.cover(of: candidate) == cover)
    }

    @Test func aCandidateWithoutACoverHasNone() async {
        let finder = MetadataFinder(lookup: lookup("p01-vertical-grid.png"), metadata: book)
        let candidate = MetadataCandidate(metadata: BookMetadata(title: "X"), catalog: .openLibrary, coverURL: nil, year: nil)

        #expect(await finder.cover(of: candidate) == nil)
    }

    // MARK: Review

    private let found = MetadataCandidate(
        metadata: BookMetadata(
            title: "The Sign of Four", authors: [.init(name: "Arthur Conan Doyle"), .init(name: "A. N. Other")],
            identifiers: [.init(value: "9780141439518", scheme: "ISBN")], publisher: "Penguin", date: "2001",
            languages: ["en"], description: "Holmes and Watson.", subjects: ["Detectives"]),
        catalog: .openLibrary, coverURL: nil, year: 2001)
    private let foundCover = BookMetadata.CoverImage.image(Data([0xFF, 0xD8]), mediaType: "image/jpeg")

    @Test func aFoundSortTitleIsReviewedAndTakenWithItsTitle() throws {
        let candidate = MetadataCandidate(metadata: BookMetadata(title: "こころ", sortTitle: "ココロ"), catalog: .openBD,
                                          coverURL: nil, year: nil)
        var review = MetadataReview(current: book, candidate: candidate, foundCover: nil)
        #expect(review.rows.map(\.field) == [.title, .sortTitle])
        review.setTaken(.title, true)
        review.setTaken(.sortTitle, true)

        let applied = review.applied(to: BookMetadata(title: "Kokoro", sortTitle: "Kokoro"))

        #expect(applied.title == "こころ" && applied.sortTitle == "ココロ")
    }

    @Test func theSortTitleIsTakenWithItsTitle() throws {
        let candidate = MetadataCandidate(metadata: BookMetadata(title: "こころ", sortTitle: "ココロ"), catalog: .openBD,
                                          coverURL: nil, year: nil)
        var review = MetadataReview(current: BookMetadata(title: "Kokoro"), candidate: candidate, foundCover: nil)
        let sortTitle = { review.rows.first { $0.field == .sortTitle }?.isTaken }
        #expect(sortTitle() == false, "A reading for a title the book keeps would sort it wrongly")

        review.setTaken(.title, true)
        #expect(sortTitle() == true)
        review.setTaken(.title, false)
        #expect(sortTitle() == false)
    }

    @Test func takingANewTitleWithoutASortTitleDropsTheOldOne() {
        var review = MetadataReview(current: book, candidate: found, foundCover: nil)
        review.setTaken(.title, true)

        let applied = review.applied(to: BookMetadata(title: "The Sign of the Four", sortTitle: "Sign of the Four, The"))

        #expect(applied.title == "The Sign of Four")
        #expect(applied.sortTitle == nil, "The old sort title belonged to the old title")
    }

    @Test func aSortTitleTheUserKeepsStays() {
        let candidate = MetadataCandidate(metadata: BookMetadata(title: "こころ", sortTitle: "ココロ"), catalog: .openBD,
                                          coverURL: nil, year: nil)
        var review = MetadataReview(current: book, candidate: candidate, foundCover: nil)
        review.setTaken(.title, true)
        review.setTaken(.sortTitle, false)

        #expect(review.applied(to: BookMetadata(title: "Kokoro", sortTitle: "Kokoro")).sortTitle == "Kokoro")
    }

    @Test func theReviewListsWhatTheCandidateFoundAgainstTheBook() {
        let review = MetadataReview(current: book, candidate: found, foundCover: foundCover)

        #expect(review.rows.map(\.field) == [.cover, .title, .authors, .isbn, .publisher, .date, .languages,
                                             .description, .subjects])
        let title = review.rows[1]
        #expect(title.current == "The Sign of the Four" && title.found == "The Sign of Four" && !title.isUnchanged)
        #expect(review.rows[3].current == "978-1-86197-271-2" && review.rows[3].found == "9780141439518")
    }

    @Test func fieldsTheCandidateLeavesEmptyAreLeftOut() {
        let review = MetadataReview(current: book, candidate: found, foundCover: nil)

        #expect(!review.rows.map(\.field).contains(.cover))
        #expect(!review.rows.map(\.field).contains(.contributors))
    }

    @Test func fieldsThatWouldNotChangeAreMarkedAndCannotBeTaken() {
        var review = MetadataReview(current: book, candidate: found, foundCover: nil)

        let unchanged = review.rows.filter(\.isUnchanged).map(\.field)
        #expect(unchanged == [.authors, .languages])
        review.setTaken(.authors, true)
        #expect(review.rows.first { $0.field == .authors }?.isTaken == false)
    }

    @Test func anISBNWrittenDifferentlyIsUnchanged() {
        var current = book
        current.identifiers = [.init(value: "9780141439518", scheme: "ISBN")]
        let review = MetadataReview(current: current, candidate: found, foundCover: nil)

        #expect(review.rows.first { $0.field == .isbn }?.isUnchanged == true)
    }

    @Test func onlyFieldsTheBookLacksAreTakenAtFirst() {
        let review = MetadataReview(current: book, candidate: found, foundCover: foundCover)

        #expect(review.rows.filter(\.isTaken).map(\.field) == [.cover, .date, .description, .subjects])
    }

    @Test func applyingChangesOnlyTheFieldsTaken() {
        var review = MetadataReview(current: book, candidate: found, foundCover: foundCover)
        review.setTaken(.title, true)
        review.setTaken(.isbn, true)
        review.setTaken(.description, false)

        let applied = review.applied(to: book)

        #expect(applied.title == "The Sign of Four")
        #expect(applied.cover == foundCover)
        #expect(applied.date == "2001" && applied.subjects == ["Detectives"])
        #expect(applied.description == nil)
        #expect(applied.publisher == "Spencer Blackett")
        #expect(applied.authors == book.authors)
        #expect(applied.identifiers == [.init(value: "urn:uuid:5c0e"), .init(value: "urn:isbn:9780141439518", scheme: "ISBN")])
    }

    @Test func anISBNTakenByABookWithoutOneIsAdded() {
        let current = BookMetadata(title: "X", identifiers: [.init(value: "urn:uuid:1")])
        var review = MetadataReview(current: current, candidate: found, foundCover: nil)
        review.setTaken(.isbn, true)

        #expect(review.applied(to: current).identifiers == [.init(value: "urn:uuid:1"), .init(value: "9780141439518", scheme: "ISBN")])
    }

    @Test func nothingTakenAppliesNothing() {
        var review = MetadataReview(current: book, candidate: found, foundCover: foundCover)
        for row in review.rows { review.setTaken(row.field, false) }

        #expect(!review.takesAnything)
        #expect(review.applied(to: book) == book)
    }

    // MARK: Applying in the editor

    @Test func applyingIsOneEditThatUndoesWhole() async throws {
        let opened = try await BookEditorTests.open()
        let before = opened.editor.metadata
        var review = MetadataReview(current: before, candidate: found, foundCover: nil)
        review.setTaken(.title, true)
        review.setTaken(.publisher, true)

        opened.editor.apply(review)

        #expect(opened.editor.metadata.title == "The Sign of Four")
        #expect(opened.editor.metadata.publisher == "Penguin")
        #expect(opened.editor.hasUnsavedChanges)
        opened.editor.undo()
        #expect(opened.editor.metadata == before)
        #expect(!opened.editor.canUndo)
    }
}
