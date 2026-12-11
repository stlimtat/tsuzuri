import BookLookup
import EPUBCore
import Foundation
import Observation

/// Find metadata's query and what it found: an ISBN, or a name and author, looked up in the catalogs.
@MainActor @Observable
final class MetadataFinder {
    enum ISBNCheck { case blank, valid, invalid }

    enum Phase: Equatable {
        case idle, searching
        /// Never empty. The warning says when a catalog failed and another answered in its place.
        case found([MetadataCandidate], warning: LookupWarning?)
        case failed(LookupError)
    }

    var isbnText: String
    var title: String
    var author: String
    private(set) var phase = Phase.idle

    private let lookup: BookLookup
    /// Each cover fetched so far, by its URL; nil for one that couldn't be.
    private var covers: [URL: BookMetadata.CoverImage?] = [:]

    /// Starts from the book's first ISBN, its name and its first author.
    init(lookup: BookLookup, metadata: BookMetadata) {
        self.lookup = lookup
        isbnText = metadata.identifiers.first(where: \.isISBN)?.isbnText ?? ""
        title = metadata.title ?? ""
        author = metadata.authors.first?.name ?? ""
    }

    var isbnCheck: ISBNCheck {
        if isbnText.allSatisfy(\.isWhitespace) { return .blank }
        return ISBN(isbnText) == nil ? .invalid : .valid
    }

    var canFindByISBN: Bool { isbnCheck == .valid && phase != .searching }
    var canSearch: Bool { !(title + author).allSatisfy(\.isWhitespace) && phase != .searching }

    func findByISBN() async {
        guard canFindByISBN, let isbn = ISBN(isbnText) else { return }
        await find { lookup in
            let result = try await lookup.lookup(isbn: isbn)
            return (result.candidates, result.warning)
        }
    }

    func search() async {
        guard canSearch else { return }
        let (title, author) = (title, author)
        await find { lookup in (try await lookup.search(title: title, author: author), nil) }
    }

    /// The candidate's cover as JPEG, fetched the first time it is asked for; nil when it has none or it can't be had.
    func cover(of candidate: MetadataCandidate) async -> BookMetadata.CoverImage? {
        guard let url = candidate.coverURL else { return nil }
        if let cover = covers[url] { return cover }
        let cover = try? await lookup.fetchCover(candidate)
        // A cancelled fetch says nothing about the cover, so the next ask tries again.
        if !Task.isCancelled { covers[url] = cover }
        return cover
    }

    private func find(_ query: @Sendable (BookLookup) async throws -> ([MetadataCandidate], LookupWarning?)) async {
        phase = .searching
        do {
            let (candidates, warning) = try await query(lookup)
            phase = candidates.isEmpty ? .failed(.noMatch) : .found(candidates, warning: warning)
        } catch let error as LookupError {
            phase = .failed(error)
        } catch {
            phase = .idle
        }
    }
}

/// One candidate's fields against the book's, each taken or not, and the metadata that taking them gives.
struct MetadataReview: Equatable {
    enum Field: CaseIterable, Sendable {
        case cover, title, authors, isbn, publisher, date, languages, description, subjects, contributors
    }

    struct Row: Identifiable, Equatable {
        let field: Field
        /// The values as text, several joined: what the book has, and what the candidate found.
        let current: String
        let found: String
        /// Taking the found value would change nothing.
        let isUnchanged: Bool
        fileprivate(set) var isTaken: Bool
        var id: Field { field }
    }

    /// The fields the candidate found a value for, in the form's order.
    private(set) var rows: [Row]
    let candidate: MetadataCandidate
    let foundCover: BookMetadata.CoverImage?

    /// At first only the fields the book has no value for are taken, so a lookup never replaces what the user wrote
    /// unless they say so.
    init(current: BookMetadata, candidate: MetadataCandidate, foundCover: BookMetadata.CoverImage?) {
        self.candidate = candidate
        self.foundCover = foundCover
        rows = Field.allCases.compactMap { field in
            if field == .cover {
                guard foundCover != nil else { return nil }
                return Row(field: field, current: "", found: "", isUnchanged: false, isTaken: current.cover == nil)
            }
            let found = Self.text(of: field, in: candidate.metadata)
            guard !found.isEmpty else { return nil }
            let mine = Self.text(of: field, in: current)
            let isUnchanged = field == .isbn ? ISBN(mine) == ISBN(found) : mine == found
            return Row(field: field, current: mine, found: found, isUnchanged: isUnchanged,
                       isTaken: !isUnchanged && mine.isEmpty)
        }
    }

    var takesAnything: Bool { rows.contains(where: \.isTaken) }

    /// Takes the field's found value or not. A field whose value wouldn't change can't be taken.
    mutating func setTaken(_ field: Field, _ taken: Bool) {
        guard let index = rows.firstIndex(where: { $0.field == field }), !rows[index].isUnchanged else { return }
        rows[index].isTaken = taken
    }

    /// `metadata` with the found value of each field taken.
    func applied(to metadata: BookMetadata) -> BookMetadata {
        var metadata = metadata
        let found = candidate.metadata
        for row in rows where row.isTaken {
            switch row.field {
            case .cover: metadata.cover = foundCover
            case .title: metadata.title = found.title
            case .authors: metadata.authors = found.authors
            case .isbn:
                guard let isbn = found.identifiers.first(where: \.isISBN)?.isbnText else { break }
                if let index = metadata.identifiers.firstIndex(where: \.isISBN) {
                    metadata.identifiers[index].isbnText = isbn
                } else {
                    metadata.identifiers.append(.init(value: isbn, scheme: "ISBN"))
                }
            case .publisher: metadata.publisher = found.publisher
            case .date: metadata.date = found.date
            case .languages: metadata.languages = found.languages
            case .description: metadata.description = found.description
            case .subjects: metadata.subjects = found.subjects
            case .contributors: metadata.contributors = found.contributors
            }
        }
        return metadata
    }

    private static func text(of field: Field, in metadata: BookMetadata) -> String {
        let text: String = switch field {
        case .cover: ""
        case .title: metadata.title ?? ""
        case .authors: metadata.authors.map(\.name).joined(separator: ", ")
        case .isbn: metadata.identifiers.first(where: \.isISBN)?.isbnText ?? ""
        case .publisher: metadata.publisher ?? ""
        case .date: metadata.date ?? ""
        case .languages: metadata.languages.joined(separator: ", ")
        case .description: metadata.description ?? ""
        case .subjects: metadata.subjects.joined(separator: ", ")
        case .contributors: metadata.contributors.map(\.name).joined(separator: ", ")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
