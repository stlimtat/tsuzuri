import Foundation

/// The children of a package's `<metadata>` (and of the EPUB 2 `dc-metadata` and `x-metadata` groups inside it), and
/// the elements each `BookMetadata` field is read from. Reading and writing both find a field's elements here, so a
/// write updates exactly what the next read will look at.
struct MetadataElements: Sendable {
    let metadata: XML.Element
    /// In document order, each group's children in place of the group.
    let entries: [XML.Element]
    /// The element holding each entry, `<metadata>` or a group, by the entry's start offset.
    let containers: [Int: XML.Element]
    /// EPUB 3 refinements by the id they refine.
    let refinements: [String: [XML.Element]]

    init(_ metadata: XML.Element) {
        var entries: [XML.Element] = []
        var containers: [Int: XML.Element] = [:]
        for child in metadata.children {
            let isGroup = child.isOPF("dc-metadata") || child.isOPF("x-metadata")
            for entry in isGroup ? child.children : [child] {
                entries.append(entry)
                containers[entry.range.lowerBound] = isGroup ? child : metadata
            }
        }
        var refinements: [String: [XML.Element]] = [:]
        for meta in entries where meta.isOPF("meta") {
            guard let target = meta.attribute("refines") else { continue }
            refinements[target.hasPrefix("#") ? String(target.dropFirst()) : target, default: []].append(meta)
        }
        self.metadata = metadata
        self.entries = entries
        self.containers = containers
        self.refinements = refinements
    }

    /// Dublin Core elements named `name`, also accepted with their `dc` prefix left undeclared, as some EPUBs do.
    func dc(_ name: String) -> [XML.Element] {
        entries.filter { ($0.namespace == XML.dc && $0.name == name) || ($0.namespace == nil && $0.name == "dc:\(name)") }
    }

    func refinements(of element: XML.Element) -> [XML.Element] {
        element.attribute("id").map { refinements[$0, default: []] } ?? []
    }

    func refinements(of element: XML.Element, _ property: String) -> [XML.Element] {
        refinements(of: element).filter { $0.attribute("property") == property }
    }

    func refinement(of element: XML.Element, _ property: String) -> String? {
        refinements(of: element, property).lazy.compactMap(\.trimmedText).first
    }

    /// EPUB 2 and calibre `<meta name="…" content="…">` elements named `name`.
    func legacyMetas(_ name: String) -> [XML.Element] {
        entries.filter { $0.isOPF("meta") && $0.attribute("refines") == nil && $0.attribute("name") == name }
    }

    func legacy(_ name: String) -> String? {
        legacyMetas(name).lazy.compactMap { $0.attribute("content").flatMap(trimmed) }.first
    }

    // MARK: Fields

    var titles: [XML.Element] { dc("title") }

    /// The title typed `main`, else the first.
    var mainTitle: XML.Element? {
        titles.first { refinement(of: $0, "title-type") == "main" } ?? titles.first
    }

    struct Person: Sendable {
        let element: XML.Element
        let value: BookMetadata.Contributor
        /// An EPUB 3 `display-seq` refinement's number.
        let sequence: Int?
    }

    /// Creators or contributors in display order: by EPUB 3 `display-seq` where given, else as listed. The role is an
    /// EPUB 3 MARC `role` refinement or an EPUB 2 `opf:role`; file-as an EPUB 3 refinement or an EPUB 2 `opf:file-as`.
    func people(_ name: String) -> [Person] {
        let listed = dc(name).enumerated().compactMap { index, element -> (key: (Int, Int), person: Person)? in
            guard let name = element.trimmedText else { return nil }
            let refinedRole = roleRefinements(of: element).first?.trimmedText
            let role = (refinedRole ?? element.opfAttribute("role").flatMap(trimmed)).map(MARCRelator.init(rawValue:))
            let fileAs = refinement(of: element, "file-as") ?? element.opfAttribute("file-as").flatMap(trimmed)
            let sequence = refinement(of: element, "display-seq").flatMap { Int($0) }
            let person = Person(element: element, value: .init(name: name, fileAs: fileAs, role: role), sequence: sequence)
            return ((sequence ?? .max, index), person)
        }
        return listed.sorted { $0.key < $1.key }.map(\.person)
    }

    /// `role` refinements in the MARC relator scheme, which is the default.
    func roleRefinements(of element: XML.Element) -> [XML.Element] {
        refinements(of: element, "role").filter { ($0.attribute("scheme") ?? "marc:relators") == "marc:relators" }
    }

    var authors: [Person] { people("creator").filter { $0.value.role == nil || $0.value.role == .author } }

    /// Creators credited other than as an author. Contributors read as these, then every `dc:contributor`.
    var creditedCreators: [Person] { people("creator").filter { $0.value.role != nil && $0.value.role != .author } }

    /// EPUB 3 collections typed `series`, not nested in another collection.
    var seriesCollections: [XML.Element] {
        entries.filter {
            $0.isOPF("meta") && $0.attribute("property") == "belongs-to-collection" && $0.attribute("refines") == nil
                && $0.trimmedText != nil && refinement(of: $0, "collection-type") == "series"
        }
    }

    /// Dates of publication, then dates with no event: the date reads from the first.
    var dates: [XML.Element] {
        let dates = dc("date")
        return dates.filter { $0.opfAttribute("event") == "publication" } + dates.filter { $0.opfAttribute("event") == nil }
    }

    var identifiers: [(element: XML.Element, value: BookMetadata.Identifier)] {
        dc("identifier").compactMap { element in
            guard let value = element.trimmedText else { return nil }
            guard let type = refinements(of: element, "identifier-type").first, let code = type.trimmedText else {
                return (element, .init(value: value, scheme: element.opfAttribute("scheme").flatMap(trimmed)))
            }
            let isONIXISBN = type.attribute("scheme") == "onix:codelist5" && (code == "02" || code == "15")
            return (element, .init(value: value, scheme: isONIXISBN ? "ISBN" : code))
        }
    }

    /// Dublin Core elements named `name` that hold text, with it.
    func texts(_ name: String) -> [(element: XML.Element, text: String)] {
        dc(name).compactMap { element in element.trimmedText.map { (element, $0) } }
    }
}

extension BookMetadata {
    init(_ metadata: MetadataElements, cover: ManifestItem?) {
        let main = metadata.mainTitle
        self.init(
            title: main?.trimmedText,
            sortTitle: main.flatMap { metadata.refinement(of: $0, "file-as") ?? $0.opfAttribute("file-as").flatMap(trimmed) }
                ?? metadata.legacy("calibre:title_sort"),
            authors: metadata.authors.map { Author(name: $0.value.name, fileAs: $0.value.fileAs) },
            series: Self.series(metadata),
            cover: cover.map { .manifestItem(id: $0.id) },
            identifiers: metadata.identifiers.map(\.value),
            publisher: metadata.texts("publisher").first?.text,
            date: metadata.dates.first?.trimmedText,
            languages: metadata.texts("language").map(\.text),
            description: metadata.texts("description").first?.text,
            subjects: metadata.texts("subject").map(\.text),
            contributors: (metadata.creditedCreators + metadata.people("contributor")).map(\.value))
    }

    /// The first EPUB 3 series collection, else calibre's series meta.
    private static func series(_ metadata: MetadataElements) -> Series? {
        if let collection = metadata.seriesCollections.first, let name = collection.trimmedText {
            return Series(name: name, number: seriesNumber(metadata.refinement(of: collection, "group-position")))
        }
        return metadata.legacy("calibre:series").map {
            Series(name: $0, number: seriesNumber(metadata.legacy("calibre:series_index")))
        }
    }

    static func seriesNumber(_ text: String?) -> Decimal? {
        guard let text = text.flatMap(trimmed), text.wholeMatch(of: /[+\-]?(\d+(\.\d*)?|\.\d+)/) != nil else { return nil }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// The value as a package that states it reads back: text with LF line breaks, without the characters XML 1.0
    /// cannot hold and without surrounding whitespace, and entries left empty dropped.
    func normalized() -> BookMetadata {
        func text(_ value: String?) -> String? {
            guard let value else { return nil }
            let lines = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            let scalars = lines.unicodeScalars.filter {
                $0 == "\t" || $0 == "\n" || $0.value >= 0x20 && $0.value != 0xFFFE && $0.value != 0xFFFF
            }
            return trimmed(String(String.UnicodeScalarView(scalars)))
        }
        func person(_ person: Contributor) -> Contributor? {
            text(person.name).map {
                Contributor(name: $0, fileAs: text(person.fileAs),
                            role: text(person.role?.rawValue).map(MARCRelator.init(rawValue:)))
            }
        }
        return BookMetadata(
            title: text(title),
            sortTitle: text(sortTitle),
            authors: authors.compactMap { author in text(author.name).map { Author(name: $0, fileAs: text(author.fileAs)) } },
            series: series.flatMap { series in
                text(series.name).map { Series(name: $0, number: series.number.flatMap { $0.isNaN ? nil : $0 }) }
            },
            cover: cover.map {
                guard case let .image(data, mediaType) = $0 else { return $0 }
                return .image(data, mediaType: text(mediaType)?.lowercased() ?? "")
            },
            identifiers: identifiers.compactMap { identifier in
                text(identifier.value).map { Identifier(value: $0, scheme: text(identifier.scheme)) }
            },
            publisher: text(publisher),
            date: text(date),
            languages: languages.compactMap(text),
            description: text(description),
            subjects: subjects.compactMap(text),
            contributors: contributors.compactMap(person))
    }
}
