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

/// The children of a package's `<metadata>` (and of the EPUB 2 `dc-metadata` and `x-metadata` groups inside it),
/// indexed the ways fields are read: EPUB 3 refinements by the id they refine, and EPUB 2 and calibre
/// `<meta name="…" content="…">` values by name.
struct MetadataElements {
    let entries: [XML.Element]
    let refinements: [String: [XML.Element]]
    let legacy: [String: String]

    init(_ metadata: XML.Element) {
        entries = metadata.children.flatMap { $0.isOPF("dc-metadata") || $0.isOPF("x-metadata") ? $0.children : [$0] }
        var refinements: [String: [XML.Element]] = [:]
        var legacy: [String: String] = [:]
        for meta in entries where meta.isOPF("meta") {
            if let target = meta.attribute("refines") {
                refinements[target.hasPrefix("#") ? String(target.dropFirst()) : target, default: []].append(meta)
            } else if let name = meta.attribute("name"), let content = meta.attribute("content").flatMap(trimmed),
                      legacy[name] == nil {
                legacy[name] = content
            }
        }
        self.refinements = refinements
        self.legacy = legacy
    }

    /// Dublin Core elements named `name`, also accepted with their `dc` prefix left undeclared, as some EPUBs do.
    func dc(_ name: String) -> [XML.Element] {
        entries.filter { ($0.namespace == XML.dc && $0.name == name) || ($0.namespace == nil && $0.name == "dc:\(name)") }
    }

    func refinements(of element: XML.Element, _ property: String) -> [XML.Element] {
        guard let id = element.attribute("id") else { return [] }
        return refinements[id, default: []].filter { $0.attribute("property") == property }
    }

    func refinement(of element: XML.Element, _ property: String) -> String? {
        refinements(of: element, property).lazy.compactMap(\.trimmedText).first
    }
}

extension BookMetadata {
    init(_ metadata: MetadataElements, cover: ManifestItem?) {
        let titles = metadata.dc("title")
        let main = titles.first { metadata.refinement(of: $0, "title-type") == "main" } ?? titles.first
        let creators = Self.people(metadata.dc("creator"), metadata)
        let dates = metadata.dc("date")

        self.init(
            title: main?.trimmedText,
            sortTitle: main.flatMap { metadata.refinement(of: $0, "file-as") ?? $0.opfAttribute("file-as").flatMap(trimmed) }
                ?? metadata.legacy["calibre:title_sort"],
            authors: creators.filter { $0.role == nil || $0.role == .author }.map { Author(name: $0.name, fileAs: $0.fileAs) },
            series: Self.series(metadata),
            cover: cover.map { .manifestItem(id: $0.id) },
            identifiers: metadata.dc("identifier").compactMap { Self.identifier($0, metadata) },
            publisher: metadata.dc("publisher").lazy.compactMap(\.trimmedText).first,
            date: (dates.first { $0.opfAttribute("event") == "publication" } ?? dates.first { $0.opfAttribute("event") == nil })?
                .trimmedText,
            languages: metadata.dc("language").compactMap(\.trimmedText),
            description: metadata.dc("description").lazy.compactMap(\.trimmedText).first,
            subjects: metadata.dc("subject").compactMap(\.trimmedText),
            contributors: creators.filter { $0.role != nil && $0.role != .author } + Self.people(metadata.dc("contributor"), metadata))
    }

    /// Creators or contributors in display order: by EPUB 3 `display-seq` where given, else as listed. The role is an
    /// EPUB 3 MARC `role` refinement or an EPUB 2 `opf:role`; file-as an EPUB 3 refinement or an EPUB 2 `opf:file-as`.
    private static func people(_ elements: [XML.Element], _ metadata: MetadataElements) -> [Contributor] {
        let listed = elements.enumerated().compactMap { index, element -> (key: (Int, Int), person: Contributor)? in
            guard let name = element.trimmedText else { return nil }
            let refinedRole = metadata.refinements(of: element, "role")
                .first { ($0.attribute("scheme") ?? "marc:relators") == "marc:relators" }?.trimmedText
            let role = (refinedRole ?? element.opfAttribute("role").flatMap(trimmed)).map(MARCRelator.init(rawValue:))
            let fileAs = metadata.refinement(of: element, "file-as") ?? element.opfAttribute("file-as").flatMap(trimmed)
            let sequence = metadata.refinement(of: element, "display-seq").flatMap { Int($0) } ?? .max
            return ((sequence, index), Contributor(name: name, fileAs: fileAs, role: role))
        }
        return listed.sorted { $0.key < $1.key }.map(\.person)
    }

    /// The EPUB 3 collection typed `series` (not one nested in another), else calibre's series meta.
    private static func series(_ metadata: MetadataElements) -> Series? {
        let collection = metadata.entries.first {
            $0.isOPF("meta") && $0.attribute("property") == "belongs-to-collection" && $0.attribute("refines") == nil
                && $0.trimmedText != nil && metadata.refinement(of: $0, "collection-type") == "series"
        }
        if let collection, let name = collection.trimmedText {
            return Series(name: name, number: seriesNumber(metadata.refinement(of: collection, "group-position")))
        }
        return metadata.legacy["calibre:series"].map {
            Series(name: $0, number: seriesNumber(metadata.legacy["calibre:series_index"]))
        }
    }

    private static func seriesNumber(_ text: String?) -> Decimal? {
        guard let text, text.wholeMatch(of: /[+\-]?(\d+(\.\d*)?|\.\d+)/) != nil else { return nil }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func identifier(_ element: XML.Element, _ metadata: MetadataElements) -> Identifier? {
        guard let value = element.trimmedText else { return nil }
        let type = metadata.refinements(of: element, "identifier-type").first
        guard let type, let code = type.trimmedText else {
            return Identifier(value: value, scheme: element.opfAttribute("scheme").flatMap(trimmed))
        }
        let isONIXISBN = type.attribute("scheme") == "onix:codelist5" && (code == "02" || code == "15")
        return Identifier(value: value, scheme: isONIXISBN ? "ISBN" : code)
    }
}
