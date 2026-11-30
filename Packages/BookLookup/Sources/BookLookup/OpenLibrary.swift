import EPUBCore
import Foundation

/// Open Library's search API (https://openlibrary.org/dev/docs/api/search). An ISBN lookup and a title and author
/// search are the same query, so both read one response shape: works, each with its edition that best matches.
enum OpenLibrary {
    static let fields = [
        "key", "title", "author_name", "subject", "editions", "editions.key", "editions.title", "editions.isbn",
        "editions.publisher", "editions.publish_date", "editions.language", "editions.cover_i",
    ].joined(separator: ",")

    static func url(isbn: ISBN) -> URL { url([("isbn", isbn.digits)]) }

    /// Nil when both are blank.
    static func url(title: String, author: String) -> URL? {
        let query = [("title", title), ("author", author)]
            .map { ($0, $1.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter { !$1.isEmpty }
        return query.isEmpty ? nil : url(query)
    }

    private static func url(_ query: [(String, String)]) -> URL {
        var components = URLComponents(string: "https://openlibrary.org/search.json")!
        components.queryItems = query.map(URLQueryItem.init) + [
            URLQueryItem(name: "fields", value: fields), URLQueryItem(name: "limit", value: "20"),
        ]
        // URLComponents leaves "+" as it is, and Open Library reads it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacing("+", with: "%2B")
        return components.url!
    }

    /// One candidate per work's best edition, in Open Library's order, keeping the first of any that share an
    /// ISBN-13. A candidate's ISBN is `preferring` when its edition lists it, as in an ISBN lookup, else the
    /// edition's first.
    static func candidates(_ data: Data, preferring wanted: ISBN?) throws(LookupError) -> [MetadataCandidate] {
        guard let docs = JSONObject(try JSONObject.parse(data, from: .openLibrary))?.fields["docs"] as? [Any] else {
            throw .malformedResponse(.openLibrary)
        }
        var seen = Set<ISBN>()
        let candidates = docs.compactMap(JSONObject.init).compactMap { work -> MetadataCandidate? in
            let edition = work["editions"]?.objects("docs").first
            guard let title = Untrusted.title(edition?.string("title")) ?? Untrusted.title(work.string("title")) else {
                return nil
            }
            let isbns = edition?.strings("isbn").compactMap(ISBN.init) ?? []
            let isbn = wanted.flatMap { isbns.contains($0) ? $0 : nil } ?? isbns.first
            if let isbn, !seen.insert(isbn).inserted { return nil }
            let year = Untrusted.year(edition?.strings("publish_date").first)
            return MetadataCandidate(
                metadata: BookMetadata(
                    title: title,
                    authors: Untrusted.list(work.strings("author_name")) {
                        Untrusted.name($0).map { BookMetadata.Author(name: $0) }
                    },
                    identifiers: isbn.map { [BookMetadata.Identifier(value: $0.digits, scheme: "ISBN")] } ?? [],
                    publisher: Untrusted.publisher(edition?.strings("publisher").first),
                    date: year.map(String.init),
                    languages: Untrusted.list(edition?.strings("language") ?? [], Untrusted.languageTag),
                    subjects: Untrusted.list(work.strings("subject"), Untrusted.subject)),
                catalog: .openLibrary,
                coverURL: edition?.int("cover_i").flatMap {
                    $0 > 0 ? URL(string: "https://covers.openlibrary.org/b/id/\($0)-L.jpg?default=false") : nil
                },
                year: year)
        }
        guard !candidates.isEmpty else { throw .noMatch }
        return candidates
    }
}
