import EPUBCore
import Foundation

/// Open Library's search API (https://openlibrary.org/dev/docs/api/search). An ISBN lookup and a title and author
/// search are the same query, so both read one response shape: works, each with its edition that best matches. The
/// search API gives no description, so an ISBN lookup reads it from the work record.
enum OpenLibrary {
    /// A candidate and the work record its description can be read from.
    struct Edition {
        let candidate: MetadataCandidate
        let work: URL?
    }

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
    static func editions(_ data: Data, preferring wanted: ISBN?) throws(LookupError) -> [Edition] {
        guard let docs = JSONObject(try JSONObject.parse(data, from: .openLibrary))?.fields["docs"] as? [Any] else {
            throw .malformedResponse(.openLibrary)
        }
        var seen = Set<ISBN>()
        let editions = docs.compactMap(JSONObject.init).compactMap { work -> Edition? in
            let edition = work["editions"]?.objects("docs").first
            guard let title = Untrusted.title(edition?.string("title")) ?? Untrusted.title(work.string("title")) else {
                return nil
            }
            let isbns = edition?.strings("isbn").compactMap(ISBN.init) ?? []
            let isbn = wanted.flatMap { isbns.contains($0) ? $0 : nil } ?? isbns.first
            if let isbn, !seen.insert(isbn).inserted { return nil }
            let year = Untrusted.year(edition?.strings("publish_date").first)
            let candidate = MetadataCandidate(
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
            return Edition(candidate: candidate, work: work.string("key").flatMap(workURL))
        }
        guard !editions.isEmpty else { throw .noMatch }
        return editions
    }

    /// The work record a search result's key names, such as "/works/OL66554W". The key comes from a response, so a key
    /// of any other shape names no record.
    private static func workURL(_ key: String) -> URL? {
        guard let id = key.wholeMatch(of: /\/works\/(OL[0-9]+W)/)?.output.1 else { return nil }
        return URL(string: "https://openlibrary.org/works/\(id).json")
    }

    /// A work record's description, which Open Library gives as a string or as a `/type/text` object.
    static func description(_ data: Data) throws(LookupError) -> String? {
        guard let work = JSONObject(try JSONObject.parse(data, from: .openLibrary)) else {
            throw .malformedResponse(.openLibrary)
        }
        return Untrusted.description(work.string("description") ?? work["description"]?.string("value"))
    }
}
