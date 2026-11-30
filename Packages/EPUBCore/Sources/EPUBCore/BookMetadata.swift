import Foundation

/// A book's descriptive metadata, shared by EPUBCore, BookLookup and the app. Opening an EPUB reads it from both the
/// EPUB 3 and the EPUB 2 forms of each field; an edit replaces the whole value.
public struct BookMetadata: Sendable, Equatable, Codable {
    public var title: String?
    public var sortTitle: String?
    /// In display order.
    public var authors: [Author]
    public var series: Series?
    public var cover: CoverImage?
    public var identifiers: [Identifier]
    public var publisher: String?
    /// As written: a W3C date such as "1813", "1813-01" or "1813-01-28".
    public var date: String?
    /// Language tags such as "en" or "ja", in the package's order.
    public var languages: [String]
    /// As written, which may be escaped HTML.
    public var description: String?
    public var subjects: [String]
    /// Everyone credited other than as an author, such as illustrators and translators.
    public var contributors: [Contributor]

    public init(
        title: String? = nil, sortTitle: String? = nil, authors: [Author] = [], series: Series? = nil,
        cover: CoverImage? = nil, identifiers: [Identifier] = [], publisher: String? = nil, date: String? = nil,
        languages: [String] = [], description: String? = nil, subjects: [String] = [], contributors: [Contributor] = []
    ) {
        self.title = title; self.sortTitle = sortTitle; self.authors = authors; self.series = series
        self.cover = cover; self.identifiers = identifiers; self.publisher = publisher; self.date = date
        self.languages = languages; self.description = description; self.subjects = subjects
        self.contributors = contributors
    }

    public struct Author: Sendable, Equatable, Codable {
        public var name: String
        /// The name as it sorts, such as "Austen, Jane".
        public var fileAs: String?

        public init(name: String, fileAs: String? = nil) { self.name = name; self.fileAs = fileAs }
    }

    public struct Contributor: Sendable, Equatable, Codable {
        public var name: String
        public var fileAs: String?
        public var role: MARCRelator?

        public init(name: String, fileAs: String? = nil, role: MARCRelator? = nil) {
            self.name = name; self.fileAs = fileAs; self.role = role
        }
    }

    public struct Series: Sendable, Equatable, Codable {
        public var name: String
        /// The book's position in the series, which may be fractional (2.5). Never NaN.
        public var number: Decimal?

        public init(name: String, number: Decimal? = nil) { self.name = name; self.number = number }
    }

    public struct Identifier: Sendable, Equatable, Codable {
        /// As written, such as "urn:isbn:9780141439518" or "9780141439518".
        public var value: String
        /// The EPUB 2 `opf:scheme` or the EPUB 3 identifier type, such as "ISBN" or "UUID". An ONIX ISBN type reads
        /// as "ISBN".
        public var scheme: String?

        public var isISBN: Bool {
            scheme?.caseInsensitiveCompare("ISBN") == .orderedSame || value.lowercased().hasPrefix("urn:isbn:")
        }

        public init(value: String, scheme: String? = nil) { self.value = value; self.scheme = scheme }
    }

    /// A cover already in the EPUB is referenced rather than copied, so a metadata value stays small, an undo
    /// history of them holds no image bytes, and saving with the cover unchanged leaves its entry alone. A new cover
    /// is image data that saving adds to the EPUB.
    public enum CoverImage: Sendable, Equatable, Codable {
        case manifestItem(id: String)
        case image(Data, mediaType: String)
    }
}

/// A MARC relator code such as "aut" or "ill" (https://id.loc.gov/vocabulary/relators).
public struct MARCRelator: RawRepresentable, Sendable, Hashable, Codable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let author = MARCRelator(rawValue: "aut")
    public static let illustrator = MARCRelator(rawValue: "ill")
    public static let editor = MARCRelator(rawValue: "edt")
}
