import Archive
import Foundation

/// What saving writes in place of the opened package document, and a cover image entry that replaces the entry at its
/// path or, when the archive has none there, is added.
struct PackageRevision: Sendable {
    var package: Data
    var cover: ArchiveItem?
    /// The obfuscated fonts whose key changed, by archive path.
    var fonts: [String: FontRekeying] = [:]
}

extension PackageDocument {
    /// The package rewritten to state `metadata`, a normalized value: each changed field in every form the package
    /// already uses and in the forms its EPUB version calls for, every other byte as it was.
    /// `paths` are the archive's entries, which a new cover image must not collide with.
    func revision(for metadata: BookMetadata, paths: Set<String>,
                  obfuscatedFonts: [String: FontObfuscation]) throws(EPUBError) -> PackageRevision {
        guard metadata != self.metadata else { return PackageRevision(package: bytes) }
        var editor = PackageEditor(self, paths: paths)
        try editor.write(metadata, over: self.metadata)
        var revision = PackageRevision(package: try editor.revisedBytes(), cover: editor.coverEntry)
        if !obfuscatedFonts.isEmpty && metadata.identifiers != self.metadata.identifiers {
            let revised = try PackageDocument(path: path, bytes: revision.package)
            for (font, obfuscation) in obfuscatedFonts {
                revision.fonts[font] = try obfuscation.rekeying(from: self, to: revised)
            }
        }
        return revision
    }
}

/// Rewrites a package document's metadata by splicing its bytes. Every range is in the original bytes; the splices
/// are applied together at the end, so an element no field touches keeps its bytes, and so do the attributes of a
/// touched element that its field doesn't own.
struct PackageEditor {
    let package: PackageDocument
    let elements: MetadataElements
    let paths: Set<String>
    /// New cover image data, for the cover item's entry.
    private(set) var coverEntry: ArchiveItem?
    private let bytes: [UInt8]
    private var splices: [(range: Range<Int>, text: String)] = []
    private var removed: Set<Int> = []
    private var usedIDs: Set<String>
    private var addedIDs: [Int: String] = [:]
    /// Elements given an `xmlns:opf` declaration, by start.
    private var declaredOPF: Set<Int> = []
    /// New elements for containers that have no element to place them after, by container start.
    private var appended: [Int: (container: XML.Element, markup: [String])] = [:]

    init(_ package: PackageDocument, paths: Set<String>) {
        self.package = package
        self.paths = paths
        elements = package.elements
        bytes = [UInt8](package.bytes)
        usedIDs = Set(([package.root] + package.root.descendants).compactMap { $0.attribute("id") })
    }

    var version: EPUBVersion { package.version }

    /// Fields go in the order OPF packages usually list them, which is the order they take when several are added at
    /// the same place.
    mutating func write(_ new: BookMetadata, over old: BookMetadata) throws(EPUBError) {
        if new.identifiers != old.identifiers { try writeIdentifiers(new.identifiers) }
        writeTitle(new, old)
        if new.authors != old.authors { writeAuthors(new.authors) }
        if new.contributors != old.contributors { writeContributors(new.contributors) }
        if new.publisher != old.publisher {
            let publishers = elements.texts("publisher").map(\.element)
            writeSingle(new.publisher, slot: publishers.first, all: publishers, "publisher")
        }
        if new.date != old.date {
            writeSingle(new.date, slot: elements.dates.first, all: elements.dates.filter { $0.trimmedText != nil }, "date")
        }
        if new.languages != old.languages { writeTexts(new.languages, "language") }
        if new.description != old.description {
            let descriptions = elements.texts("description").map(\.element)
            writeSingle(new.description, slot: descriptions.first, all: descriptions, "description")
        }
        if new.subjects != old.subjects { writeTexts(new.subjects, "subject") }
        if new.series != old.series { writeSeries(new.series) }
        if new.cover != old.cover { try writeCover(new.cover) }
    }

    // MARK: Fields

    /// The main title, and the sort title: a `file-as` refinement of the title in EPUB 3, calibre's title-sort meta
    /// in EPUB 2 or with no title, plus whatever other forms the package has.
    private mutating func writeTitle(_ new: BookMetadata, _ old: BookMetadata) {
        var title = elements.mainTitle
        var titleRemoved = false
        var sortTitleWritten = false
        if new.title != old.title {
            switch (new.title, title) {
            case let (value?, slot?):
                setText(slot, value)
            case let (value?, nil):
                let placement = tail(dc: "title")
                let container = container(placement)
                if version == .epub3, let sortTitle = new.sortTitle {
                    let id = newID("title")
                    insert([element("title", XML.dc, [("id", id)], text: value, in: container),
                            refinement(id, "file-as", sortTitle, in: container)], placement)
                    sortTitleWritten = true
                } else {
                    insert([element("title", XML.dc, text: value, in: container)], placement)
                }
            case (nil, _):
                for element in elements.titles where element.trimmedText != nil { remove(element) }
                title = title.flatMap { isRemoved($0) ? nil : $0 }
                titleRemoved = true
            }
        }
        guard new.sortTitle != old.sortTitle || titleRemoved && new.sortTitle != nil else { return }

        let refinements = title.map { elements.refinements(of: $0, "file-as") } ?? []
        let attributes = title?.opfAttributes("file-as") ?? []
        let calibre = elements.legacyMetas("calibre:title_sort")
        guard let sortTitle = new.sortTitle else {
            refinements.forEach { remove($0) }
            attributes.forEach { removeAttribute($0) }
            calibre.forEach { remove($0) }
            return
        }
        refinements.forEach { setText($0, sortTitle) }
        attributes.forEach { setAttribute($0, sortTitle) }
        calibre.forEach { set("content", sortTitle, on: $0) }
        if version == .epub3, let title {
            if refinements.isEmpty {
                let id = id(of: title)
                insert([refinement(id, "file-as", sortTitle, in: container(of: title))], .after(title))
            }
        } else if !sortTitleWritten && calibre.isEmpty {
            insertMeta([("name", "calibre:title_sort"), ("content", sortTitle)])
        }
    }

    /// A field read from the first of `all`'s elements: `slot`.
    private mutating func writeSingle(_ value: String?, slot: XML.Element?, all: [XML.Element], _ name: String) {
        switch (value, slot) {
        case let (value?, slot?):
            setText(slot, value)
        case let (value?, nil):
            let placement = tail(dc: name)
            insert([element(name, XML.dc, text: value, in: container(placement))], placement)
        case (nil, _):
            all.forEach { remove($0) }
        }
    }

    /// A list of Dublin Core elements named `name`, such as the languages.
    private mutating func writeTexts(_ values: [String], _ name: String) {
        let slots = elements.texts(name)
        let steps = align(slots.map(\.text), values, ==)
        let placements = placements(steps, { slots[$0].element }, tail: tail(dc: name))
        for step in steps {
            switch step {
            case let .pair(slot, value):
                setText(slots[slot].element, values[value])
            case let .remove(slot):
                remove(slots[slot].element)
            case let .insert(value):
                let placement = placements[value]!
                insert([element(name, XML.dc, text: values[value], in: container(placement))], placement)
            }
        }
    }

    private mutating func writeAuthors(_ authors: [BookMetadata.Author]) {
        let slots = elements.authors
        let values = authors.map { BookMetadata.Contributor(name: $0.name, fileAs: $0.fileAs, role: .author) }
        let steps = align(slots, values) { $0.value.name == $1.name && $0.value.fileAs == $1.fileAs }
        writePeople(slots, values, steps, "creator", writesRole: false, tail: tail(dc: "creator"))
    }

    /// Credited creators keep their places while they lead the list with a role other than author. From the first
    /// contributor that can't, everyone is a `dc:contributor`, which reads after them, so the order given survives.
    private mutating func writeContributors(_ contributors: [BookMetadata.Contributor]) {
        let credited = elements.creditedCreators
        let slots = credited + elements.people("contributor")
        var steps = align(slots, contributors, { $0.value == $1 })
        let firstContributor = steps.firstIndex {
            switch $0 {
            case let .pair(slot, value):
                slot >= credited.count || contributors[value].role == nil || contributors[value].role == .author
            case .insert: true
            case .remove: false
            }
        } ?? steps.endIndex
        steps = steps[..<firstContributor] + steps[firstContributor...].flatMap { step -> [Step] in
            guard case let .pair(slot, value) = step, slot < credited.count else { return [step] }
            return [.remove(slot: slot), .insert(value: value)]
        }
        let tail = elements.dc("contributor").last.map { .after($0) } ?? tail(dc: "creator")
        writePeople(slots, contributors, steps, "contributor", writesRole: true, tail: tail) { $0 >= credited.count }
    }

    /// People named by `dc:` `name` elements, in the order `values` gives. `inList` names the slots whose elements
    /// order the inserted people; their order rests on `display-seq` refinements where any has one, and those are
    /// then numbered afresh when someone joins.
    private mutating func writePeople(_ slots: [MetadataElements.Person], _ values: [BookMetadata.Contributor],
                                      _ steps: [Step], _ name: String, writesRole: Bool, tail: Placement,
                                      inList: (Int) -> Bool = { _ in true }) {
        let placements = placements(steps, { inList($0) ? slots[$0].element : nil }, tail: tail)
        let joins = steps.contains { if case .insert = $0 { true } else { false } }
        let sequenced = joins && steps.contains {
            if case let .pair(slot, _) = $0 { inList(slot) && slots[slot].sequence != nil } else { false }
        }
        var position = 0
        for step in steps {
            switch step {
            case let .remove(slot):
                remove(slots[slot].element)
            case let .pair(slot, value):
                let (element, old, new) = (slots[slot].element, slots[slot].value, values[value])
                setText(element, new.name)
                if old.fileAs != new.fileAs {
                    writeProperty(new.fileAs, "file-as", of: element, refinements: elements.refinements(of: element, "file-as"))
                }
                if writesRole && old.role != new.role {
                    writeProperty(new.role?.rawValue, "role", of: element, refinements: elements.roleRefinements(of: element),
                                  scheme: "marc:relators")
                }
                guard inList(slot) else { continue }
                position += 1
                if sequenced { writeSequence(position, of: element) }
            case let .insert(value):
                position += 1
                let placement = placements[value]!
                let person = values[value]
                let container = container(placement)
                var attributes: [(String, String)] = []
                var refined: [(property: String, value: String, scheme: String?)] = []
                if version == .epub2 {
                    attributes += person.role.map { [("opf:role", $0.rawValue)] } ?? []
                    attributes += person.fileAs.map { [("opf:file-as", $0)] } ?? []
                } else {
                    refined += person.role.map { [("role", $0.rawValue, "marc:relators")] } ?? []
                    refined += person.fileAs.map { [("file-as", $0, nil)] } ?? []
                }
                if sequenced { refined.append(("display-seq", "\(position)", nil)) }
                let id = refined.isEmpty ? nil : newID(name)
                if let id { attributes.insert(("id", id), at: 0) }
                let refinements = refined.map { refinement(id!, $0.property, $0.value, scheme: $0.scheme, in: container) }
                insert([element(name, XML.dc, attributes, text: person.name, in: container)] + refinements, placement)
            }
        }
    }

    /// A person's `file-as` or `role`: every refinement and OPF attribute that states it is updated, or removed for
    /// nil, and the form the EPUB version calls for is added if the package lacks it.
    private mutating func writeProperty(_ value: String?, _ property: String, of element: XML.Element,
                                        refinements: [XML.Element], scheme: String? = nil) {
        let attributes = element.opfAttributes(property)
        guard let value else {
            refinements.forEach { remove($0) }
            attributes.forEach { removeAttribute($0) }
            return
        }
        refinements.forEach { setText($0, value) }
        attributes.forEach { setAttribute($0, value) }
        if version == .epub3 && refinements.isEmpty {
            let id = id(of: element)
            insert([refinement(id, property, value, scheme: scheme, in: container(of: element))], .after(element))
        } else if version == .epub2 && attributes.isEmpty {
            addOPFAttribute(property, value, to: element)
        }
    }

    private mutating func writeSequence(_ position: Int, of element: XML.Element) {
        writeRefinement("\(position)", "display-seq", of: element)
    }

    /// The element's refinements stating `property`: updated, removed for nil, or added if it has none.
    private mutating func writeRefinement(_ value: String?, _ property: String, of element: XML.Element,
                                          unchanged: (String?) -> Bool = { _ in false }) {
        let refinements = elements.refinements(of: element, property)
        guard let value else { return refinements.forEach { remove($0) } }
        guard refinements.isEmpty else {
            return refinements.filter { !unchanged($0.trimmedText) }.forEach { setText($0, value) }
        }
        let id = id(of: element)
        insert([refinement(id, property, value, in: container(of: element))], .after(element))
    }

    /// Identifiers, in place where they can be. EPUB 3 types one with an `identifier-type` refinement, as an ONIX code
    /// for an ISBN, and EPUB 2 with `opf:scheme`. Leaving out the package's unique identifier is refused.
    private mutating func writeIdentifiers(_ identifiers: [BookMetadata.Identifier]) throws(EPUBError) {
        let slots = elements.identifiers
        let steps = align(slots, identifiers) { $0.value == $1 }
        let unique = package.root.attribute("unique-identifier")
        for case let .remove(slot) in steps where unique != nil && slots[slot].element.attribute("id") == unique {
            throw .uniqueIdentifierRemoved
        }
        let placements = placements(steps, { slots[$0].element }, tail: tail(dc: "identifier"))
        for step in steps {
            switch step {
            case let .remove(slot):
                remove(slots[slot].element)
            case let .pair(slot, value):
                let (element, old, new) = (slots[slot].element, slots[slot].value, identifiers[value])
                setText(element, new.value)
                guard old.scheme != new.scheme else { continue }
                elements.refinements(of: element, "identifier-type").forEach { remove($0) }
                element.opfAttributes("scheme").forEach { removeAttribute($0) }
                guard let scheme = new.scheme else { continue }
                if version == .epub3 {
                    let id = id(of: element)
                    insert([identifierType(id, scheme, of: new.value, in: container(of: element))], .after(element))
                } else {
                    addOPFAttribute("scheme", scheme, to: element)
                }
            case let .insert(value):
                let placement = placements[value]!
                let container = container(placement)
                let identifier = identifiers[value]
                switch (version, identifier.scheme) {
                case let (.epub3, scheme?):
                    let id = newID("identifier")
                    insert([element("identifier", XML.dc, [("id", id)], text: identifier.value, in: container),
                            identifierType(id, scheme, of: identifier.value, in: container)], placement)
                case let (.epub2, scheme?):
                    insert([element("identifier", XML.dc, [("opf:scheme", scheme)], text: identifier.value, in: container)],
                           placement)
                case (_, nil):
                    insert([element("identifier", XML.dc, text: identifier.value, in: container)], placement)
                }
            }
        }
    }

    /// ONIX code list 5 types an ISBN-13 as 15 and an ISBN-10 as 02.
    private func identifierType(_ id: String, _ scheme: String, of value: String, in container: XML.Element) -> String {
        guard scheme.caseInsensitiveCompare("ISBN") == .orderedSame else {
            return refinement(id, "identifier-type", scheme, in: container)
        }
        let digits = value.replacing(/^urn:isbn:/.ignoresCase(), with: "").filter { $0.isNumber || $0 == "X" || $0 == "x" }
        return refinement(id, "identifier-type", digits.count == 13 ? "15" : "02", scheme: "onix:codelist5", in: container)
    }

    /// The series: in EPUB 3 a `belongs-to-collection` typed `series` with its `group-position`, and in both versions
    /// calibre's series and series-index metas. A number is rewritten only where it differs, so "1.0" stays for 1.
    private mutating func writeSeries(_ series: BookMetadata.Series?) {
        let collections = elements.seriesCollections
        let names = elements.legacyMetas("calibre:series")
        let indexes = elements.legacyMetas("calibre:series_index")
        guard let series else { return (collections + names + indexes).forEach { remove($0) } }
        let number = series.number.map { "\($0)" }
        let sameNumber = { (text: String?) in BookMetadata.seriesNumber(text) == series.number }

        if let collection = collections.first {
            setText(collection, series.name)
            writeRefinement(number, "group-position", of: collection, unchanged: sameNumber)
        } else if version == .epub3 {
            let placement = metaTail
            let container = container(placement)
            let id = newID("series")
            insert([element("meta", XML.opf, [("property", "belongs-to-collection"), ("id", id)], text: series.name,
                            in: container),
                    refinement(id, "collection-type", "series", in: container)]
                   + (number.map { [refinement(id, "group-position", $0, in: container)] } ?? []), placement)
        }

        if names.isEmpty { insertMeta([("name", "calibre:series"), ("content", series.name)]) }
        names.forEach { set("content", series.name, on: $0) }
        guard let number else { return indexes.forEach { remove($0) } }
        if indexes.isEmpty { insertMeta([("name", "calibre:series_index"), ("content", number)]) }
        indexes.filter { !sameNumber($0.attribute("content")) }.forEach { set("content", number, on: $0) }
    }

    /// The media types EPUB allows for images, with the extension and compression a new cover file takes.
    static let imageTypes: [String: (extension: String, method: CompressionMethod)] = [
        "image/jpeg": ("jpg", .stored), "image/png": ("png", .stored), "image/gif": ("gif", .stored),
        "image/webp": ("webp", .stored), "image/svg+xml": ("svg", .deflated),
    ]

    /// The cover: the image item that EPUB 3 marks `cover-image` and `<meta name="cover">` names in both versions, and
    /// that guide references to the old cover image now point to. New image data replaces the cover item's bytes, so a
    /// cover page that shows it shows the new one, or becomes a new item when the book has no cover item.
    private mutating func writeCover(_ cover: BookMetadata.CoverImage?) throws(EPUBError) {
        let manifest = package.root.child("manifest")!
        let items = manifest.children.filter { $0.isOPF("item") }
        func element(of item: ManifestItem) -> XML.Element? { items.first { $0.attribute("id") == item.id } }

        var target: (id: String, path: String, href: String, element: XML.Element?)?
        switch cover {
        case nil:
            break
        case let .manifestItem(id)?:
            guard let item = package.manifest.first(where: { $0.id == id }), item.mediaType.hasPrefix("image/"),
                  let path = item.path, paths.contains(path), let element = element(of: item)
            else { throw .invalidCover }
            target = (id, path, item.href, element)
        case let .image(data, mediaType)?:
            guard let type = Self.imageTypes[mediaType], !data.isEmpty else { throw .invalidCover }
            if let item = package.coverItem, let path = item.path, let element = element(of: item) {
                if item.mediaType != mediaType { set("media-type", mediaType, on: element) }
                coverEntry = ArchiveItem(path: path, contents: data, method: type.method)
                target = (item.id, path, item.href, element)
            } else {
                let directory = package.path.split(separator: "/").dropLast().joined(separator: "/")
                let taken = Set(paths.map { $0.lowercased() })
                let href = (1...).lazy.map { $0 == 1 ? "cover.\(type.extension)" : "cover-\($0).\(type.extension)" }
                    .first { !taken.contains((directory.isEmpty ? $0 : "\(directory)/\($0)").lowercased()) }!
                let path = directory.isEmpty ? href : "\(directory)/\(href)"
                let id = usedIDs.contains("cover-image") ? newID("cover-image") : "cover-image"
                usedIDs.insert(id)
                let placement: Placement = items.last.map { .after($0) } ?? .end(manifest)
                let properties = version == .epub3 ? [("properties", "cover-image")] : []
                insert([self.element("item", XML.opf, [("id", id), ("href", href), ("media-type", mediaType)] + properties,
                                     in: manifest)], placement)
                coverEntry = ArchiveItem(path: path, contents: data, method: type.method)
                target = (id, path, href, nil)
            }
        }

        for item in items {
            let isTarget = target?.element.map { $0.range == item.range } ?? false
            let properties = words(item.attribute("properties"))
            guard let attribute = item.attributes.first(where: { $0.name == "properties" && $0.namespace == nil }) else {
                if isTarget && version == .epub3 { addAttribute("properties", "cover-image", to: item) }
                continue
            }
            if properties.contains("cover-image") && !isTarget {
                let others = properties.filter { $0 != "cover-image" }
                if others.isEmpty { removeAttribute(attribute) } else { setAttribute(attribute, others.joined(separator: " ")) }
            } else if isTarget && version == .epub3 && !properties.contains("cover-image") {
                setAttribute(attribute, (properties + ["cover-image"]).joined(separator: " "))
            }
        }

        let metas = elements.legacyMetas("cover")
        if let target {
            if metas.isEmpty { insertMeta([("name", "cover"), ("content", target.id)]) }
            metas.forEach { set("content", target.id, on: $0) }
        } else {
            metas.forEach { remove($0) }
        }

        guard let guide = package.root.child("guide") else { return }
        let directory = package.path.split(separator: "/").dropLast().joined(separator: "/")
        let references = guide.children.filter { $0.isOPF("reference") }
        let images = references.filter { reference in
            guard PackageDocument.coverTypes.contains(reference.attribute("type") ?? ""),
                  let path = reference.attribute("href").flatMap({ resolve($0, from: directory) }) else { return false }
            return package.manifest.contains { $0.path == path && $0.mediaType.hasPrefix("image/") }
        }
        if let target {
            for reference in images where reference.attribute("href").flatMap({ resolve($0, from: directory) }) != target.path {
                set("href", target.href, on: reference)
            }
        } else if !images.isEmpty && images.count == references.count {
            remove(guide)
        } else {
            images.forEach { remove($0) }
        }
    }

    // MARK: Lists

    enum Step: Equatable {
        case pair(slot: Int, value: Int)
        case remove(slot: Int)
        case insert(value: Int)
    }

    /// The edit that turns `slots` into `values`, in the values' order with removals among them: a longest run of
    /// equal items is kept in place, items between kept ones are paired in order and rewritten in place, and the rest
    /// are removed or inserted. A rewrite in place keeps an element's id and the attributes and refinements its field
    /// doesn't own.
    func align<Slot, Value>(_ slots: [Slot], _ values: [Value], _ same: (Slot, Value) -> Bool) -> [Step] {
        var common = Array(repeating: Array(repeating: 0, count: values.count + 1), count: slots.count + 1)
        for i in slots.indices.reversed() {
            for j in values.indices.reversed() {
                common[i][j] = same(slots[i], values[j]) ? common[i + 1][j + 1] + 1 : max(common[i + 1][j], common[i][j + 1])
            }
        }
        var kept: [(Int, Int)] = []
        var (i, j) = (0, 0)
        while i < slots.count && j < values.count {
            if same(slots[i], values[j]) && common[i][j] == common[i + 1][j + 1] + 1 {
                kept.append((i, j))
                (i, j) = (i + 1, j + 1)
            } else if common[i + 1][j] >= common[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        var steps: [Step] = []
        (i, j) = (0, 0)
        for (keptSlot, keptValue) in kept + [(slots.count, values.count)] {
            let paired = min(keptSlot - i, keptValue - j)
            steps += (0..<paired).map { .pair(slot: i + $0, value: j + $0) }
            steps += (i + paired..<keptSlot).map { .remove(slot: $0) }
            steps += (j + paired..<keptValue).map { .insert(value: $0) }
            if keptSlot < slots.count { steps.append(.pair(slot: keptSlot, value: keptValue)) }
            (i, j) = (keptSlot + 1, keptValue + 1)
        }
        return steps
    }

    /// Where each inserted value goes so that the list's elements stay in the values' order: after the element of the
    /// value before it, else before the element of the value after it, else at `tail`. `element` names the element of
    /// a slot in this list, or nil for a slot whose order is kept another way.
    func placements(_ steps: [Step], _ element: (Int) -> XML.Element?, tail: Placement) -> [Int: Placement] {
        var placements: [Int: Placement] = [:]
        var current: Placement?
        var waiting: [Int] = []
        for step in steps {
            switch step {
            case let .pair(slot, _):
                guard let element = element(slot) else { continue }
                for value in waiting { placements[value] = .before(element) }
                waiting = []
                current = .after(element)
            case let .insert(value):
                if let current { placements[value] = current } else { waiting.append(value) }
            case .remove:
                break
            }
        }
        for value in waiting { placements[value] = tail }
        return placements
    }

    // MARK: Placing new elements

    enum Placement {
        /// After the element and the refinements that directly follow it.
        case after(XML.Element)
        case before(XML.Element)
        /// At the end of a container that has no element to place it after.
        case end(XML.Element)
    }

    /// After the last Dublin Core element named `name`, else the last Dublin Core element, else the last entry.
    func tail(dc name: String) -> Placement {
        let last = elements.dc(name).last
            ?? elements.entries.last { $0.namespace == XML.dc || $0.name.hasPrefix("dc:") } ?? elements.entries.last
        return last.map { .after($0) } ?? .end(elements.metadata)
    }

    /// After the last `<meta>`, else the last entry.
    var metaTail: Placement {
        let last = elements.entries.last { $0.isOPF("meta") } ?? elements.entries.last
        return last.map { .after($0) } ?? .end(elements.metadata)
    }

    func container(_ placement: Placement) -> XML.Element {
        switch placement {
        case let .after(element), let .before(element): container(of: element)
        case let .end(container): container
        }
    }

    func container(of element: XML.Element) -> XML.Element {
        elements.containers[element.range.lowerBound] ?? path(to: element).dropLast().last ?? package.root
    }

    /// The elements from the root down to `element`.
    private func path(to element: XML.Element) -> [XML.Element] {
        var path = [package.root]
        while path.last!.range != element.range,
              let child = path.last!.children.first(where: { $0.range.contains(element.range.lowerBound) && $0.range.upperBound >= element.range.upperBound }) {
            path.append(child)
        }
        return path
    }

    mutating func insert(_ markup: [String], _ placement: Placement) {
        switch placement {
        case let .after(element):
            let separator = separator(before: element)
            splice(blockEnd(element)..<blockEnd(element), markup.map { separator + $0 }.joined())
        case let .before(element):
            let separator = separator(before: element)
            splice(element.range.lowerBound..<element.range.lowerBound, markup.map { $0 + separator }.joined())
        case let .end(container):
            appended[container.range.lowerBound, default: (container, [])].markup += markup
        }
    }

    private mutating func insertMeta(_ attributes: [(String, String)], text: String? = nil) {
        let placement = metaTail
        insert([element("meta", XML.opf, attributes, text: text, in: container(placement))], placement)
    }

    /// The end of `element` and of the refinements that directly follow it, which refine it or one another.
    private func blockEnd(_ element: XML.Element) -> Int {
        guard let index = elements.entries.firstIndex(where: { $0.range == element.range }) else { return element.range.upperBound }
        var ids = Set([element.attribute("id")].compactMap { $0 })
        var end = element.range.upperBound
        let container = elements.containers[element.range.lowerBound]?.range
        for entry in elements.entries[(index + 1)...] {
            guard elements.containers[entry.range.lowerBound]?.range == container, entry.isOPF("meta"),
                  let target = entry.attribute("refines"), ids.contains(target.hasPrefix("#") ? String(target.dropFirst()) : target)
            else { break }
            if let id = entry.attribute("id") { ids.insert(id) }
            end = entry.range.upperBound
        }
        return end
    }

    /// The line break and indentation before `element`, or the spaces before it when it shares a line.
    private func separator(before element: XML.Element) -> String {
        var start = element.range.lowerBound
        while start > 0, [0x20, 0x09].contains(bytes[start - 1]) { start -= 1 }
        if start > 0, bytes[start - 1] == 0x0A {
            start -= 1
            if start > 0, bytes[start - 1] == 0x0D { start -= 1 }
        }
        return String(decoding: bytes[start..<element.range.lowerBound], as: UTF8.self)
    }

    // MARK: New markup

    /// A new element in `container`, named with a prefix in scope there for `namespace`, or declaring one. An
    /// attribute named `opf:…` is an OPF attribute, given a prefix the same way.
    func element(_ local: String, _ namespace: String, _ attributes: [(String, String)] = [], text: String? = nil,
                 in container: XML.Element) -> String {
        let scope = scope(container)
        var declarations: [(String, String)] = []
        let name: String
        if scope[""] == namespace || namespace == XML.opf && scope[""] == nil && container.namespace == nil {
            name = local
        } else if let prefix = prefix(for: namespace, in: scope) {
            name = "\(prefix):\(local)"
        } else if namespace == XML.dc {
            name = "dc:\(local)"
            declarations.append(("xmlns:dc", namespace))
        } else {
            name = local
            declarations.append(("xmlns", namespace))
        }
        var named = attributes
        if attributes.contains(where: { $0.0.hasPrefix("opf:") }) {
            let opf = prefix(for: XML.opf, in: scope) ?? "opf"
            if prefix(for: XML.opf, in: scope) == nil { declarations.append(("xmlns:opf", XML.opf)) }
            named = attributes.map { ($0.0.hasPrefix("opf:") ? "\(opf)\($0.0.dropFirst(3))" : $0.0, $0.1) }
        }
        let written = (declarations + named).map { " \($0.0)=\"\(escapeAttribute($0.1))\"" }.joined()
        return text.map { "<\(name)\(written)>\(escapeText($0))</\(name)>" } ?? "<\(name)\(written)/>"
    }

    /// An EPUB 3 refinement of the element with id `id`.
    func refinement(_ id: String, _ property: String, _ value: String, scheme: String? = nil,
                    in container: XML.Element) -> String {
        element("meta", XML.opf, [("refines", "#\(id)"), ("property", property)] + (scheme.map { [("scheme", $0)] } ?? []),
                text: value, in: container)
    }

    /// The namespaces in scope inside `element`, by prefix.
    private func scope(_ element: XML.Element) -> [String: String] {
        path(to: element).reduce(into: [:]) { scope, node in scope.merge(node.declarations) { $1 } }
    }

    private func prefix(for namespace: String, in scope: [String: String]) -> String? {
        scope.filter { $0.key != "" && $0.value == namespace }.keys.sorted().first
    }

    mutating func newID(_ base: String) -> String {
        var number = 1
        while usedIDs.contains("\(base)-\(number)") { number += 1 }
        usedIDs.insert("\(base)-\(number)")
        return "\(base)-\(number)"
    }

    /// Adds the OPF attribute `local` under a prefix in scope for the OPF namespace, declaring `opf` if none is.
    private mutating func addOPFAttribute(_ local: String, _ value: String, to element: XML.Element) {
        if let prefix = prefix(for: XML.opf, in: scope(element)) { return addAttribute("\(prefix):\(local)", value, to: element) }
        if declaredOPF.insert(element.range.lowerBound).inserted { addAttribute("xmlns:opf", XML.opf, to: element) }
        addAttribute("opf:\(local)", value, to: element)
    }

    /// The element's id, given one if it has none.
    mutating func id(of element: XML.Element) -> String {
        if let id = element.attribute("id") ?? addedIDs[element.range.lowerBound] { return id }
        let id = newID(element.name.split(separator: ":").last.map(String.init) ?? "id")
        addAttribute("id", id, to: element)
        addedIDs[element.range.lowerBound] = id
        return id
    }

    // MARK: Splices

    func isRemoved(_ element: XML.Element) -> Bool { removed.contains(element.range.lowerBound) }

    private mutating func splice(_ range: Range<Int>, _ text: String) { splices.append((range, text)) }

    /// Replaces the element's content with `text`, or opens an empty-element tag to hold it.
    mutating func setText(_ element: XML.Element, _ text: String) {
        guard element.trimmedText != text else { return }
        if let content = element.contentRange {
            splice(content, escapeText(text))
        } else {
            splice((element.range.upperBound - 2)..<element.range.upperBound, ">\(escapeText(text))</\(element.qualifiedName)>")
        }
    }

    mutating func setAttribute(_ attribute: XML.Attribute, _ value: String) {
        guard attribute.value != value else { return }
        splice(attribute.valueRange, escapeAttribute(value))
    }

    mutating func addAttribute(_ name: String, _ value: String, to element: XML.Element) {
        let end = element.contentRange.map { $0.lowerBound - 1 } ?? element.range.upperBound - 2
        splice(end..<end, " \(name)=\"\(escapeAttribute(value))\"")
    }

    /// Sets the unprefixed attribute `name`, adding it if absent.
    mutating func set(_ name: String, _ value: String, on element: XML.Element) {
        if let attribute = element.attributes.first(where: { $0.name == name && $0.namespace == nil }) {
            setAttribute(attribute, value)
        } else {
            addAttribute(name, value, to: element)
        }
    }

    mutating func removeAttribute(_ attribute: XML.Attribute) {
        var start = attribute.range.lowerBound
        while start > 0, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[start - 1]) { start -= 1 }
        splice(start..<attribute.range.upperBound, "")
    }

    /// Removes the element, the line it sits on if it has one to itself, and its refinements.
    mutating func remove(_ element: XML.Element) {
        guard removed.insert(element.range.lowerBound).inserted else { return }
        var start = element.range.lowerBound
        while start > 0, [0x20, 0x09].contains(bytes[start - 1]) { start -= 1 }
        if start > 0, bytes[start - 1] == 0x0A {
            start -= 1
            if start > 0, bytes[start - 1] == 0x0D { start -= 1 }
        }
        splice(start..<element.range.upperBound, "")
        for refinement in elements.refinements(of: element) { remove(refinement) }
    }

    /// The original bytes with every splice applied, text written in the package's encoding. Splices that overlap, as
    /// elements sharing an id can make them, fail with `invalidPackage`.
    func revisedBytes() throws(EPUBError) -> Data {
        var all = splices
        for (container, markup) in appended.values {
            let separator = separator(before: container)
            let inner = markup.map { separator + "  " + $0 }.joined()
            if let content = container.contentRange {
                all.append((content.lowerBound..<content.lowerBound, inner))
            } else {
                all.append(((container.range.upperBound - 2)..<container.range.upperBound,
                            ">" + inner + separator + "</\(container.qualifiedName)>"))
            }
        }
        let ordered = all.enumerated().sorted {
            ($0.element.range.lowerBound, $0.element.range.upperBound, $0.offset)
                < ($1.element.range.lowerBound, $1.element.range.upperBound, $1.offset)
        }.map(\.element)
        var result = Data(capacity: bytes.count)
        var cursor = 0
        for (range, text) in ordered {
            guard range.lowerBound >= cursor else { throw .invalidPackage("an edit overlaps another; do elements share an id?") }
            result.append(contentsOf: bytes[cursor..<range.lowerBound])
            result.append(contentsOf: encoded(text))
            cursor = range.upperBound
        }
        result.append(contentsOf: bytes[cursor...])
        return result
    }

    /// UTF-8, or in another ASCII-compatible encoding ASCII with character references for everything else.
    private func encoded(_ text: String) -> [UInt8] {
        guard !package.isUTF8 else { return Array(text.utf8) }
        return text.unicodeScalars.flatMap { scalar in
            scalar.isASCII ? [UInt8(scalar.value)] : Array("&#x\(String(scalar.value, radix: 16, uppercase: true));".utf8)
        }
    }
}

private func escapeText(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
}

/// Quotes and markup as entities, and tabs and line breaks as character references, which a parser would otherwise
/// read back as spaces.
private func escapeAttribute(_ value: String) -> String {
    escapeText(value).replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
        .replacingOccurrences(of: "\t", with: "&#9;").replacingOccurrences(of: "\n", with: "&#10;")
}
