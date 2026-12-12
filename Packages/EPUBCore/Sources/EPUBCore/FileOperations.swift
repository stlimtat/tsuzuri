import Foundation

/// A link left pointing at nothing by a delete: where it is, and its value as written with references decoded.
public struct BrokenLink: Sendable, Hashable {
    public let path: String
    public let line: Int
    public let column: Int
    public let href: String

    public init(path: String, line: Int, column: Int, href: String) {
        self.path = path
        self.line = line
        self.column = column
        self.href = href
    }
}

/// Adding, renaming, deleting and moving reading-order files. Each runs on the package as it last read and throws
/// `.packageMalformed` while it doesn't, and each leaves every entry it doesn't name byte-identical. In the files it
/// does name, only the elements and attribute values it is about change.
extension EPUBDocument {
    /// Moves `item` to `position` in the reading order, counted after taking it out. Only the order of the
    /// `<itemref>` elements changes; the table of contents is left alone.
    public mutating func moveSpineItem(_ item: SpineItem, to position: Int) throws(EPUBError) {
        let (package, index) = try spinePosition(of: item)
        let items = package.spine.items
        guard (0..<items.count).contains(position) else { throw .spinePositionOutOfRange(position) }
        guard position != index else { return }
        var copy = self
        try copy.settleMetadata()
        let base = copy.base
        let itemrefs = base.knownItemrefs
        let bytes = [UInt8](base.bytes)
        let moving = itemrefs[index]
        var rest = itemrefs
        rest.remove(at: index)
        let removal = lineStart(of: moving, in: bytes)..<moving.range.upperBound
        let markup = Array(bytes[moving.range])
        let insertion: (at: Int, bytes: [UInt8])
        if position < rest.count {
            let target = rest[position]
            insertion = (target.range.lowerBound, markup + bytes[lineStart(of: target, in: bytes)..<target.range.lowerBound])
        } else {
            let last = rest[rest.count - 1]
            insertion = (last.range.upperBound, Array(bytes[lineStart(of: last, in: bytes)..<last.range.lowerBound]) + markup)
        }
        var result: [UInt8] = []
        if insertion.at <= removal.lowerBound {
            result = Array(bytes[..<insertion.at]) + insertion.bytes + bytes[insertion.at..<removal.lowerBound] + bytes[removal.upperBound...]
        } else {
            result = Array(bytes[..<removal.lowerBound]) + bytes[removal.upperBound..<insertion.at] + insertion.bytes + bytes[insertion.at...]
        }
        try copy.adopt(PackageDocument(path: packagePath, bytes: Data(result)))
        self = copy
    }

    /// Adds a blank XHTML file after `item` in the reading order, in its directory: `untitled.xhtml`, or the next of
    /// `untitled-2.xhtml` and so on that no file there has. It follows the book's version's template, with the
    /// language of the book and the stylesheet links of the file it follows. The new entry goes at the end of the
    /// archive. No table of contents entry is added.
    @discardableResult
    public mutating func addSpineItem(after item: SpineItem) throws(EPUBError) -> SpineItem {
        let (package, index) = try spinePosition(of: item)
        var copy = self
        try copy.settleMetadata()
        let base = copy.base
        let folder = directory(of: item.item.path ?? resolve(item.item.href, from: directory(of: packagePath)) ?? "")
        var number = 1
        func candidate() -> String { number == 1 ? "untitled" : "untitled-\(number)" }
        while copy.isTaken("\(candidate()).xhtml", in: folder) { number += 1 }
        let name = "\(candidate()).xhtml"
        let path = folder.isEmpty ? name : "\(folder)/\(name)"
        let ids = Set(base.root.descendants.compactMap { $0.attribute("id") })
        var idNumber = number
        func id() -> String { idNumber == 1 ? "untitled" : "untitled-\(idNumber)" }
        while ids.contains(id()) { idNumber += 1 }
        let newID = id()

        let manifestElement = base.root.child("manifest")!
        let itemElement = manifestElement.children.first { $0.isOPF("item") && $0.attribute("id") == item.item.id }
        let itemref = base.knownItemrefs[index]
        var editor = PackageEditor(base, paths: Set(copy.order))
        let href = replacingLastSegment(of: item.item.href, with: name) ?? Self.percentEncoded(name)
        let placement: PackageEditor.Placement = itemElement.map { .after($0) }
            ?? manifestElement.children.last(where: { $0.isOPF("item") }).map { .after($0) } ?? .end(manifestElement)
        editor.insert([editor.element("item", XML.opf, [("id", newID), ("href", href), ("media-type", "application/xhtml+xml")],
                                      in: editor.container(placement))], placement)
        editor.insert([editor.element("itemref", XML.opf, [("idref", newID)], in: editor.container(of: itemref))], .after(itemref))

        let stylesheets = (try? copy.currentBytes(of: item.item.path ?? "")).map(Self.stylesheetLinks) ?? []
        copy.order.append(path)
        copy.addedMethods[path] = .deflated
        copy.replaced[path] = Self.template(package.version, language: copy.metadata.languages.first, stylesheets: stylesheets)
        try copy.adopt(PackageDocument(path: packagePath, bytes: editor.revisedBytes()))
        self = copy
        return try copy.spineItem(newID)
    }

    /// Renames the file `item` names to `name` with its extension kept, in the same directory, and rewrites every
    /// link that resolved to it: the manifest href, guide references, the nav document, the NCX and the `href`, `src`
    /// and `xlink:href` values of every content document, a malformed one included. The entry keeps its place in the
    /// archive. Renaming to the name it has changes nothing.
    @discardableResult
    public mutating func renameSpineItem(_ item: SpineItem, to name: String) throws(EPUBError) -> SpineItem {
        _ = try spinePosition(of: item)
        guard let old = item.item.path else { throw .archive(.entryNotFound(item.item.href)) }
        let folder = directory(of: old)
        let oldName = old.split(separator: "/").last.map(String.init) ?? old
        let fileExtension = oldName.dropFirst().contains(".") ? "." + (oldName.split(separator: ".").last ?? "") : ""
        let newName = name + fileExtension
        try validate(name, fileName: newName, in: folder, excluding: old)
        let new = folder.isEmpty ? newName : "\(folder)/\(newName)"
        guard new != old else { return item }

        var copy = self
        try copy.settleMetadata()
        if let index = copy.order.firstIndex(of: old) {
            copy.order[index] = new
            copy.sources[new] = copy.sources.removeValue(forKey: old)
            copy.replaced[new] = copy.replaced.removeValue(forKey: old)
            copy.addedMethods[new] = copy.addedMethods.removeValue(forKey: old)
            if copy.inheritedMalformed.remove(old) != nil { copy.inheritedMalformed.insert(new) }
        }
        let target = old.precomposedStringWithCanonicalMapping
        let encoded = Self.percentEncoded(newName)
        func rewrite(_ data: Data, holder: String) -> Data? {
            let scanner = MarkupScanner(data)
            let base = self.directory(of: holder)
            var replacements: [(range: Range<Int>, text: String)] = []
            for attribute in scanner.tags.flatMap(\.attributes) where Self.linkAttributes.contains(attribute.name) {
                guard resolve(attribute.value, from: base) == target else { continue }
                // A value without references is rewritten as written; one with them is read first, so a `#` a
                // reference spells isn't taken for a fragment.
                let raw = !attribute.raw.contains("&")
                guard let value = replacingLastSegment(of: raw ? attribute.raw : attribute.value, with: encoded) else { continue }
                replacements.append((attribute.valueRange, raw ? value : Self.escapeAttribute(value)))
            }
            return replacements.isEmpty ? nil : scanner.replacing(replacements)
        }
        for holder in copy.linkHolders(renaming: (old, new)) {
            guard let bytes = try? copy.currentBytes(of: holder), let rewritten = rewrite(bytes, holder: holder) else { continue }
            copy.replaceLinks(of: holder, before: bytes, with: rewritten)
        }
        let package = rewrite(copy.base.bytes, holder: packagePath) ?? copy.base.bytes
        try copy.adopt(PackageDocument(path: packagePath, bytes: package))
        self = copy
        return try copy.spineItem(item.item.id)
    }

    /// Deletes the file `item` names: its entry, its manifest item and itemrefs, its guide references, and the nav
    /// document `<li>` and NCX entries that point at it, whose child entries move up one level. Returns the links in
    /// other files that now point at nothing. Refused for the nav document and for the last file in the reading order.
    @discardableResult
    public mutating func deleteSpineItem(_ item: SpineItem) throws(EPUBError) -> [BrokenLink] {
        let (package, _) = try spinePosition(of: item)
        if item.item.properties.contains("nav") { throw .navigationDocument }
        if package.spine.items.allSatisfy({ $0.item.id == item.item.id }) { throw .lastSpineItem }
        var copy = self
        try copy.settleMetadata()
        let base = copy.base
        let path = item.item.path?.precomposedStringWithCanonicalMapping
        var editor = PackageEditor(base, paths: Set(copy.order))
        for itemref in base.root.child("spine")?.children ?? [] where itemref.isOPF("itemref") && itemref.attribute("idref") == item.item.id {
            editor.remove(itemref)
        }
        for element in base.root.child("manifest")?.children ?? [] where element.isOPF("item") && element.attribute("id") == item.item.id {
            editor.remove(element)
        }
        let opfDirectory = directory(of: packagePath)
        for reference in base.root.child("guide")?.children ?? [] where reference.isOPF("reference") {
            if let path, reference.attribute("href").flatMap({ resolve($0, from: opfDirectory) }) == path { editor.remove(reference) }
        }
        try copy.adopt(PackageDocument(path: packagePath, bytes: editor.revisedBytes()))
        guard let path else { self = copy; return [] }

        for old in copy.order where old.precomposedStringWithCanonicalMapping == path {
            copy.sources[old] = nil
            copy.replaced[old] = nil
            copy.addedMethods[old] = nil
            copy.inheritedMalformed.remove(old)
        }
        copy.order.removeAll { $0.precomposedStringWithCanonicalMapping == path }
        for toc in [package.navigation.document, package.navigation.ncx].compactMap({ $0?.path }) where toc != path {
            guard let bytes = try? copy.currentBytes(of: toc), let edited = TableOfContents.removing(path, from: bytes, at: toc) else { continue }
            copy.replaceLinks(of: toc, before: bytes, with: edited)
        }
        var broken: [BrokenLink] = []
        for holder in copy.linkHolders() {
            guard let bytes = try? copy.currentBytes(of: holder) else { continue }
            let scanner = MarkupScanner(bytes)
            let base = directory(of: holder)
            for attribute in scanner.tags.flatMap(\.attributes) where Self.linkAttributes.contains(attribute.name) {
                guard resolve(attribute.value, from: base) == path else { continue }
                let position = scanner.position(of: attribute.start)
                broken.append(BrokenLink(path: holder, line: position.line, column: position.column, href: attribute.value))
            }
        }
        self = copy
        return broken
    }

    // MARK: Internals

    /// Bytes a file operation gives a file whose links it changed. A file that wasn't well-formed before isn't made
    /// so by a link change, and it doesn't block a save until the user edits it.
    private mutating func replaceLinks(of path: String, before: Data, with bytes: Data) {
        if replaced[path] == nil, SaveProblem(notWellFormed: before, at: path) != nil { inheritedMalformed.insert(path) }
        replaced[path] = bytes
    }

    static let linkAttributes: Set = ["href", "src", "xlink:href"]
    private static let holderTypes: Set = ["application/xhtml+xml", "image/svg+xml", PackageDocument.ncxType]

    /// The package as it last read, and the item's place in its reading order.
    private func spinePosition(of item: SpineItem) throws(EPUBError) -> (Package, Int) {
        switch package {
        case let .malformed(problem, _): throw .packageMalformed(line: problem.line, column: problem.column)
        case let .parsed(package):
            guard let index = package.spine.items.firstIndex(where: { $0.item.id == item.item.id }) else {
                throw .notInSpine(item.item.id)
            }
            return (package, index)
        }
    }

    private func spineItem(_ id: String) throws(EPUBError) -> SpineItem {
        guard let item = spine.items.first(where: { $0.item.id == id }) else { throw .notInSpine(id) }
        return item
    }

    /// The entries of the content documents, nav document and NCX, after a rename from `renaming.old` to its `new`.
    private func linkHolders(renaming: (old: String, new: String)? = nil) -> [String] {
        let entries = Set(order)
        return manifest.filter { Self.holderTypes.contains($0.mediaType) }.compactMap(\.path)
            .map { $0 == renaming?.old ? renaming!.new : $0 }
            .filter(entries.contains)
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    private func directory(of path: String) -> String { path.split(separator: "/").dropLast().joined(separator: "/") }

    /// Whether a file in `directory`, other than `excluding`, has `fileName` after normalisation and case folding.
    private func isTaken(_ fileName: String, in directory: String, excluding: String? = nil) -> Bool {
        let folded = Self.folded(fileName)
        let paths = Set(order).union(manifest.compactMap(\.path))
        return paths.contains { path in
            path != excluding && self.directory(of: path) == directory
                && Self.folded(String(path.split(separator: "/").last ?? "")) == folded
        }
    }

    private static func folded(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil).precomposedStringWithCanonicalMapping
    }

    private func validate(_ name: String, fileName: String, in directory: String, excluding: String) throws(EPUBError) {
        if name.isEmpty { throw .invalidFileName(.empty) }
        if let scalar = name.unicodeScalars.first(where: Self.isDisallowed) {
            throw .invalidFileName(.disallowedCharacter(Character(scalar)))
        }
        if name.hasSuffix(".") { throw .invalidFileName(.endsWithDot) }
        if fileName.utf8.count > 255 { throw .invalidFileName(.tooLong) }
        if isTaken(fileName, in: directory, excluding: excluding) { throw .invalidFileName(.taken) }
    }

    /// Whether OCF disallows the character in file names: the ASCII it names, controls, private use, tags, specials and
    /// noncharacters.
    private static func isDisallowed(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return "/\\:*?\"<>|".unicodeScalars.contains(scalar)
            || value < 0x20 || (0x7F...0x9F).contains(value)
            || (0xE000...0xF8FF).contains(value) || value >= 0xF0000
            || (0xFDD0...0xFDEF).contains(value) || value & 0xFFFE == 0xFFFE
            || (0xFFF0...0xFFFF).contains(value) || (0xE0000...0xE0FFF).contains(value)
    }

    /// The reference with its last path segment replaced, keeping any directories before it and its query and fragment.
    private func replacingLastSegment(of reference: String, with segment: String) -> String? {
        let end = reference.firstIndex { $0 == "#" || $0 == "?" } ?? reference.endIndex
        let path = reference[..<end]
        var segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let last = segments.lastIndex(where: { !$0.isEmpty && $0 != "." }) else { return nil }
        segments[last] = segment
        return segments.joined(separator: "/") + reference[end...]
    }

    /// The name percent-encoded for an href: every character but ASCII letters, digits and `-._~`.
    static func percentEncoded(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.utf8.map { byte in
            let scalar = Unicode.Scalar(byte)
            return byte < 0x80 && (CharacterSet.alphanumerics.contains(scalar) || "-._~".unicodeScalars.contains(scalar))
                ? String(Character(scalar)) : String(format: "%%%02X", byte)
        }.joined()
    }

    /// The `<link>` start tags whose `rel` includes `stylesheet`, as written, closed as XML empty elements.
    private static func stylesheetLinks(_ data: Data) -> [String] {
        let scanner = MarkupScanner(data)
        return scanner.tags.filter { tag in
            tag.name.lowercased() == "link"
                && tag.attributes.contains { $0.name == "rel" && words($0.value.lowercased()).contains("stylesheet") }
        }.map { tag in
            var markup = scanner.string(tag.range)
            if !markup.hasSuffix("/>"), markup.hasSuffix(">") { markup = String(markup.dropLast()) + "/>" }
            return markup
        }
    }

    /// A blank file: polyglot XHTML5 for EPUB 3, XHTML 1.1 for EPUB 2, which has no `lang` attribute.
    private static func template(_ version: EPUBVersion, language: String?, stylesheets: [String]) -> Data {
        let lang = language.map { escape($0) }
        let head = (["<title>Untitled</title>"] + stylesheets).map { "  " + $0 }.joined(separator: "\n")
        let text = switch version {
        case .epub3: """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"\(lang.map { " xml:lang=\"\($0)\" lang=\"\($0)\"" } ?? "")>
            <head>
            \(head)
            </head>
            <body>
            </body>
            </html>

            """
        case .epub2: """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
            <html xmlns="http://www.w3.org/1999/xhtml"\(lang.map { " xml:lang=\"\($0)\"" } ?? "")>
            <head>
            \(head)
            </head>
            <body>
              <p></p>
            </body>
            </html>

            """
        }
        return Data(text.utf8)
    }

    private static func escapeAttribute(_ value: String) -> String {
        escape(value).replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }
}

extension PackageDocument {
    /// The spine's `<itemref>` elements that name a manifest item, in the order `spine.items` lists them.
    var knownItemrefs: [XML.Element] {
        let ids = Set(manifest.map(\.id))
        return (root.child("spine")?.children ?? []).filter { $0.isOPF("itemref") && $0.attribute("idref").map(ids.contains) == true }
    }
}

/// Where the line `element` starts on begins, if it has the line to itself: the line break before its indentation.
func lineStart(of element: XML.Element, in bytes: [UInt8]) -> Int {
    lineStart(before: element.range.lowerBound, in: bytes)
}

func lineStart(before offset: Int, in bytes: [UInt8]) -> Int {
    var start = offset
    while start > 0, [0x20, 0x09].contains(bytes[start - 1]) { start -= 1 }
    guard start > 0, bytes[start - 1] == 0x0A else { return offset }
    start -= 1
    if start > 0, bytes[start - 1] == 0x0D { start -= 1 }
    return start
}

/// Removing a deleted file's entries from a nav document or NCX, keeping every other byte.
enum TableOfContents {
    /// The file without the entries that point at `path`, their child entries moved up one level; nil when no entry
    /// points at it or the file doesn't read as XML.
    static func removing(_ path: String, from data: Data, at holder: String) -> Data? {
        guard let root = try? XML.parse(data, path: holder).root else { return nil }
        let bytes = [UInt8](data)
        let directory = holder.split(separator: "/").dropLast().joined(separator: "/")
        let isNCX = root.name == "ncx"
        func isEntry(_ element: XML.Element, inNav: Bool) -> Bool {
            isNCX ? ["navPoint", "pageTarget", "navTarget"].contains(element.name) : inNav && element.name == "li"
        }
        func targets(_ entry: XML.Element) -> Bool {
            let link = isNCX
                ? entry.children.first { $0.name == "content" }?.attribute("src")
                : entry.children.first { $0.name == "a" || $0.name == "span" }?.attribute("href")
            return link.flatMap { resolve($0, from: directory) } == path
        }
        func children(_ entry: XML.Element) -> [XML.Element] {
            isNCX ? entry.children.filter { isEntry($0, inNav: true) }
                : entry.children.filter { $0.name == "ol" }.flatMap { $0.children.filter { $0.name == "li" } }
        }
        /// What stands in for an entry: itself with its own edits, or, when it points at `path`, its children's.
        func replacement(_ entry: XML.Element) -> [[UInt8]] {
            targets(entry) ? children(entry).flatMap(replacement) : [render(entry, inNav: true)]
        }
        func render(_ element: XML.Element, inNav: Bool) -> [UInt8] {
            var result: [UInt8] = []
            var cursor = element.range.lowerBound
            for (range, text) in edits(in: element, inNav: inNav) {
                result += bytes[cursor..<range.lowerBound] + text
                cursor = range.upperBound
            }
            return result + bytes[cursor..<element.range.upperBound]
        }
        func removal(_ element: XML.Element) -> (Range<Int>, [UInt8]) {
            (lineStart(of: element, in: bytes)..<element.range.upperBound, [])
        }
        func edits(in element: XML.Element, inNav: Bool) -> [(Range<Int>, [UInt8])] {
            let inNav = inNav || element.name == "nav"
            var found: [(Range<Int>, [UInt8])] = []
            for child in element.children {
                if isEntry(child, inNav: inNav) {
                    guard targets(child) else { found += edits(in: child, inNav: inNav); continue }
                    let parts = replacement(child)
                    let separator = Array(bytes[lineStart(of: child, in: bytes)..<child.range.lowerBound])
                    found.append(parts.isEmpty ? removal(child)
                                 : (child.range, Array(parts.joined(separator: separator.isEmpty ? [] : separator))))
                } else if !isNCX, inNav, child.name == "ol", element.name == "li",
                          child.children.filter({ $0.name == "li" }).allSatisfy({ targets($0) && replacement($0).isEmpty }) {
                    found.append(removal(child))
                } else {
                    found += edits(in: child, inNav: inNav)
                }
            }
            return found
        }
        let all = edits(in: root, inNav: false)
        guard !all.isEmpty else { return nil }
        var result: [UInt8] = []
        var cursor = 0
        for (range, text) in all {
            result += bytes[cursor..<range.lowerBound] + text
            cursor = range.upperBound
        }
        return Data(result + bytes[cursor...])
    }
}
