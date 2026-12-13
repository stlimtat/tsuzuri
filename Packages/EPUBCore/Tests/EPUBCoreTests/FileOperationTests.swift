import Archive
import EPUBCore
import Foundation
import Testing

/// M3.2: adding, renaming, deleting and moving reading-order files, under the preservation rules: every entry an
/// operation doesn't name stays byte-identical, and in the files it does name only the elements and attribute values
/// the operation is about differ.
@Suite struct FileOperationTests {
    // MARK: Helpers

    func save(_ document: EPUBDocument) throws -> URL {
        let url = try temporaryURL()
        try document.save(to: url)
        return url
    }

    func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    /// A link as the test reads it, apart from EPUBCore: the file holding it, the entry it names and its fragment.
    struct Link: Hashable, CustomStringConvertible {
        let holder: String
        let target: String
        let fragment: String?
        var description: String { "\(holder) → \(target)\(fragment.map { "#\($0)" } ?? "")" }
    }

    static var linkAttribute: Regex<(Substring, name: Substring, double: Substring?, single: Substring?)> { /(?<name>href|src|xlink:href)\s*=\s*(?:"(?<double>[^"]*)"|'(?<single>[^']*)')/  }

    /// Every href, src and xlink:href in the package document and the content documents that names an entry, resolved
    /// with Foundation's URL rules.
    func links(_ document: EPUBDocument) throws -> [Link] {
        let types: Set = ["application/xhtml+xml", "application/x-dtbncx+xml", "image/svg+xml"]
        let holders = [document.packagePath]
            + document.manifest.filter { types.contains($0.mediaType) }.compactMap(\.path).filter { document.entries.contains($0) }
        return try holders.flatMap { holder in
            try text(document.contents(of: holder)).matches(of: Self.linkAttribute).compactMap { match -> Link? in
                let raw = String(match.output.double ?? match.output.single ?? "")
                let value = raw.replacingOccurrences(of: "&amp;", with: "&")
                guard let base = URL(string: "epub:///" + (holder.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? holder)),
                      let url = URL(string: value, relativeTo: base)?.absoluteURL, url.scheme == "epub" else { return nil }
                let path = String(url.path.dropFirst()).precomposedStringWithCanonicalMapping
                guard !path.isEmpty, path != holder || raw.first != "#" else { return nil }
                return Link(holder: holder, target: path, fragment: url.fragment)
            }
        }
    }

    /// The text with every link attribute's value emptied, so two texts compare equal when only link values differ.
    func withoutLinkValues(_ text: String) -> String {
        text.replacing(Self.linkAttribute) { "\($0.output.name)=\"\"" }
    }

    /// The package text without the elements matching `pattern`, and without blank lines.
    func withoutElements(_ text: String, _ pattern: some RegexComponent) -> String {
        text.replacing(pattern, with: "").split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
    }

    func entries(_ url: URL) throws -> [String: Data] {
        let reader = try ArchiveReader(contentsOf: url)
        return try Dictionary(uniqueKeysWithValues: reader.entries.map { ($0.path, try reader.data(for: $0.path)) })
    }

    /// Every entry the source and saved book share, other than `except`, has the same bytes.
    func expectUnchanged(_ source: URL, _ saved: URL, except: Set<String>, _ comment: String) throws {
        let before = try entries(source), after = try entries(saved)
        for (path, bytes) in before where !except.contains(path) && path != "mimetype" {
            #expect(after[path] == bytes, "\(comment): \(path)")
        }
    }

    /// Reading-order files that can be renamed or deleted: in the archive, and not the nav document.
    func ordinary(_ document: EPUBDocument) -> [SpineItem] {
        document.spine.items.filter { $0.item.path.map(document.entries.contains) == true && !$0.item.properties.contains("nav") }
    }

    // MARK: Move

    @Test(arguments: Fixtures.books)
    func movingAFileChangesOnlyTheReadingOrder(_ name: String) throws {
        var document = try Fixtures.open(name)
        // Most fixtures hold one file, so each gets a second to move.
        let added = try document.addSpineItem(after: try #require(document.spine.items.first))
        let items = document.spine.items
        let before = text(try document.contents(of: document.packagePath))
        let last = try #require(items.last)
        try document.moveSpineItem(last, to: 0)
        let expected = [last.item.id] + items.dropLast().map(\.item.id)
        #expect(document.spine.items.map(\.item.id) == expected, "\(name)")
        try document.moveSpineItem(document.spine.items[0], to: items.count - 1)
        try document.moveSpineItem(document.spine.items.first { $0.item.id == added.item.id }!, to: 0)
        let final = [added.item.id] + items.map(\.item.id).filter { $0 != added.item.id }

        let saved = try save(document)
        #expect(try EPUBDocument(contentsOf: saved).spine.items.map(\.item.id) == final, "\(name)")
        try expectUnchanged(Fixtures.url(name), saved, except: [document.packagePath], name)
        let itemrefs = /\s*<(?:\w+:)?itemref\b[^>]*>/
        #expect(try withoutElements(text(entries(saved)[document.packagePath]!), itemrefs) == withoutElements(before, itemrefs), "\(name)")
    }

    @Test func movingWithinTheReadingOrder() throws {
        var document = try EPUBDocument(contentsOf: Books.make(files: ["a", "b", "c", "d"]))
        let ids = { document.spine.items.map(\.item.id) }
        try document.moveSpineItem(document.spine.items[0], to: 2)
        #expect(ids() == ["b", "c", "a", "d"])
        try document.moveSpineItem(document.spine.items[1], to: 3)
        #expect(ids() == ["b", "a", "d", "c"])
        try document.moveSpineItem(document.spine.items[2], to: 2)
        #expect(ids() == ["b", "a", "d", "c"])
        #expect(throws: EPUBError.spinePositionOutOfRange(4)) { try document.moveSpineItem(document.spine.items[0], to: 4) }
    }

    // MARK: Add

    @Test(arguments: Fixtures.books)
    func addingAFileAddsABlankFileAfterTheSelectedOne(_ name: String) throws {
        var document = try Fixtures.open(name)
        guard let first = document.spine.items.first, let firstPath = first.item.path else { return }
        let added = try document.addSpineItem(after: first)
        #expect(document.spine.items.map(\.item.id) == [first.item.id, added.item.id] + document.spine.items.dropFirst(2).map(\.item.id))
        let directory = firstPath.split(separator: "/").dropLast().joined(separator: "/")
        let path = try #require(added.item.path)
        #expect(path == (directory.isEmpty ? "untitled.xhtml" : "\(directory)/untitled.xhtml"))
        #expect(document.entries.last == path)
        #expect(added.item.mediaType == "application/xhtml+xml")
        #expect(document.saveProblems() == [])

        let saved = try save(document)
        let reopened = try EPUBDocument(contentsOf: saved)
        #expect(reopened.spine.items.map(\.item.id) == document.spine.items.map(\.item.id))
        try expectUnchanged(Fixtures.url(name), saved, except: [document.packagePath], name)
        let newElements = try Regex("\\s*<(?:\\w+:)?(?:item|itemref)\\b[^>]*\"\(added.item.id)\"[^>]*>")
        #expect(try withoutElements(text(entries(saved)[document.packagePath]!), newElements)
                == withoutElements(text(entries(Fixtures.url(name))[document.packagePath]!), newElements), "\(name)")
    }

    @Test func aNewFileFollowsTheTemplateOfTheBooksVersion() throws {
        for (name, version) in [("epub3-reflowable", EPUBVersion.epub3), ("epub2-reflowable", .epub2)] {
            var document = try Fixtures.open(name)
            let first = try #require(document.spine.items.first)
            let added = try document.addSpineItem(after: first)
            let file = text(try document.contents(of: try #require(added.item.path)))
            let language = try #require(document.metadata.languages.first)
            #expect(file.contains("xml:lang=\"\(language)\""), "\(name)")
            if version == .epub3 {
                #expect(file.contains("<!DOCTYPE html>"))
                #expect(file.contains("xmlns:epub=\"http://www.idpf.org/2007/ops\""))
                #expect(file.contains(" lang=\"\(language)\""))
            } else {
                #expect(file.contains("-//W3C//DTD XHTML 1.1//EN"))
            }
            let source = text(try document.contents(of: try #require(first.item.path)))
            let stylesheets = source.matches(of: /<link\b[^>]*rel="stylesheet"[^>]*>/).map { String($0.output) }
            #expect(!stylesheets.isEmpty, "\(name) has a stylesheet to copy")
            for link in stylesheets { #expect(file.contains(link), "\(link)") }
            #expect(XMLWellFormed(file), "\(name)")
        }
    }

    @Test func eachNewFileGetsTheNextFreeName() throws {
        var document = try EPUBDocument(contentsOf: Books.make(files: ["a", "Untitled"]))
        let first = try document.addSpineItem(after: document.spine.items[0])
        let second = try document.addSpineItem(after: first)
        #expect(first.item.path == "untitled-2.xhtml")
        #expect(second.item.path == "untitled-3.xhtml")
        #expect(document.spine.items.map(\.item.path) == ["a.xhtml", "untitled-2.xhtml", "untitled-3.xhtml", "Untitled.xhtml"])
        #expect(Set(document.manifest.map(\.id)).count == document.manifest.count)
    }

    // MARK: Rename

    @Test(arguments: Fixtures.books)
    func renamingAFileUpdatesEveryLinkToIt(_ name: String) throws {
        var document = try Fixtures.open(name)
        guard let item = ordinary(document).first, let old = item.item.path else { return }
        let before = try links(document)
        let index = try #require(document.entries.firstIndex(of: old))
        let renamed = try document.renameSpineItem(item, to: "renamed")
        let new = try #require(renamed.item.path)
        let directory = old.split(separator: "/").dropLast().joined(separator: "/")
        let extensionPart = old.split(separator: ".").count > 1 ? ".\(old.split(separator: ".").last!)" : ""
        #expect(new == (directory.isEmpty ? "" : "\(directory)/") + "renamed" + extensionPart)
        #expect(document.entries[index] == new)

        let saved = try save(document)
        let reopened = try EPUBDocument(contentsOf: saved)
        let rename = { (path: String) in path == old ? new : path }
        let expected = Set(before.map { Link(holder: rename($0.holder), target: rename($0.target), fragment: $0.fragment) })
        #expect(Set(try links(reopened)) == expected, "\(name)")
        #expect(reopened.spine.items.map(\.item.id) == document.spine.items.map(\.item.id))

        let source = try entries(Fixtures.url(name)), result = try entries(saved)
        #expect(result[new] != nil && result[old] == nil)
        for (path, bytes) in source where path != "mimetype" {
            let after = try #require(result[rename(path)], "\(name): \(path)")
            if after != bytes {
                #expect(withoutLinkValues(text(after)) == withoutLinkValues(text(bytes)), "\(name): \(path)")
            }
        }
    }

    @Test func aMalformedNeighboursLinkIsRewrittenAndNothingElse() throws {
        let broken = #"<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Unclosed <a href='one.xhtml#p2'>one</a> <img src="one.xhtml"></body>"#
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "broken"], contents: ["broken": broken]))
        try document.renameSpineItem(document.spine.items[0], to: "first")
        let rewritten = text(try document.contents(of: "broken.xhtml"))
        #expect(rewritten == broken.replacingOccurrences(of: "'one.xhtml#p2'", with: "'first.xhtml#p2'")
            .replacingOccurrences(of: "\"one.xhtml\"", with: "\"first.xhtml\""))
        // The neighbour arrived malformed and only its links changed, so it doesn't block the save.
        #expect(document.saveProblems() == [])
        _ = try save(document)

        // Once the user edits it, it is checked again.
        try document.replaceContents(of: "broken.xhtml", with: Data((rewritten + " ").utf8))
        #expect(document.saveProblems().map(\.path) == ["broken.xhtml"])
    }

    @Test func aWellFormedNeighbourIsStillCheckedAfterARename() throws {
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"]))
        try document.replaceContents(of: "two.xhtml", with: Data(#"<html xmlns="http://www.w3.org/1999/xhtml"><body><a href="one.xhtml">x</a><p></body></html>"#.utf8))
        try document.renameSpineItem(document.spine.items[0], to: "first")
        #expect(document.saveProblems().map(\.path) == ["two.xhtml"])
    }

    /// Only the file name is rewritten: every reference around it stays as written.
    @Test(arguments: [
        ("one.xhtml#a&nbsp;b", "new.xhtml#a&nbsp;b"), ("one.xhtml?q=&copy;&amp;r", "new.xhtml?q=&copy;&amp;r"),
        ("one.xhtml#&frac12;", "new.xhtml#&frac12;"), ("one.xhtml#a&#10;b&#9;c&#13;d", "new.xhtml#a&#10;b&#9;c&#13;d"),
        (".&#x2F;one&#46;xhtml&#35;&#233;", ".&#x2F;new.xhtml&#35;&#233;"), ("one.xhtml#a'b&apos;", "new.xhtml#a'b&apos;"),
    ])
    func referencesAroundTheNameStayAsWritten(_ href: String, _ expected: String) throws {
        let page = { (href: String) in "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><a href=\"\(href)\">a</a></body></html>" }
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"], contents: ["two": page(href)]))
        try document.renameSpineItem(document.spine.items[0], to: "new")
        #expect(text(try document.contents(of: "two.xhtml")) == page(expected))
    }

    @Test(arguments: ["&#x20BB7;.xhtml", "&#134071;.xhtml", "&#x0000020BB7;.xhtml", "./&#x20BB7;&#x2E;xhtml"])
    func aNameSpelledWithALongReferenceIsReplacedWhole(_ href: String) throws {
        let page = { (href: String) in "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><a href=\"\(href)#x\">a</a></body></html>" }
        var document = try EPUBDocument(contentsOf: Books.make(files: ["\u{20BB7}", "two"], contents: ["two": page(href)]))
        try document.renameSpineItem(document.spine.items[0], to: "new")
        #expect(text(try document.contents(of: "two.xhtml")) == page(href.hasPrefix("./") ? "./new.xhtml" : "new.xhtml"))
    }

    @Test func aManifestHrefWithALongReferenceKeepsItsDirectory() throws {
        var document = try EPUBDocument(contentsOf: Books.make(files: ["\u{20BB7}/one", "two"]))
        let opf = text(try document.contents(of: "content.opf"))
        try document.replaceContents(of: "content.opf", with: Data(
            opf.replacingOccurrences(of: "href=\"\u{20BB7}/one", with: "href=\"&#x20BB7;/one").utf8))
        try document.renameSpineItem(document.spine.items[0], to: "new")
        #expect(text(try document.contents(of: "content.opf")).contains(#"href="&#x20BB7;/new.xhtml""#))
        #expect(document.saveProblems() == [])
    }

    @Test func aLatin1FileKeepsItsBytesAroundARewrittenLink() throws {
        let page = { (name: String) in
            "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>\u{E9}</p><a href=\"\(name).xhtml#\u{E9}&amp;\">a</a></body></html>"
                .data(using: .isoLatin1)!
        }
        var document = try EPUBDocument(contentsOf: Books.make(files: ["caf\u{E9}", "two"], data: ["two": page("caf\u{E9}")]))
        try document.renameSpineItem(document.spine.items[0], to: "new")
        #expect(try document.contents(of: "two.xhtml") == page("new"))
    }

    @Test func aMalformedFileGivenItsOwnBytesStillDoesNotBlock() throws {
        let broken = Data(#"<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Unclosed <a href="one.xhtml">one</a></body></html>"#.utf8)
        // As an editor commits a file nobody changed, before and after the rename.
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"], data: ["two": broken]))
        try document.replaceContents(of: "two.xhtml", with: broken)
        try document.renameSpineItem(document.spine.items[0], to: "first")
        #expect(document.saveProblems() == [])
        try document.replaceContents(of: "two.xhtml", with: document.contents(of: "two.xhtml"))
        #expect(document.saveProblems() == [])
    }

    @Test func aFileTheBookLacksCannotBeRenamed() throws {
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "ghost"], missing: ["ghost"]))
        #expect(throws: EPUBError.archive(.entryNotFound("ghost.xhtml"))) { try document.renameSpineItem(document.spine.items[1], to: "found") }
        #expect(document.saveProblems() == [])
    }

    @Test func mediaOverlaysFollowARenameAndReportADelete() throws {
        let overlay = #"<smil xmlns="http://www.w3.org/ns/SMIL" xmlns:epub="http://www.idpf.org/2007/ops" version="3.0"><body epub:textref="one.xhtml"><par><text src="one.xhtml#p"/></par></body></smil>"#
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"], overlay: overlay))
        try document.renameSpineItem(document.spine.items[0], to: "new")
        #expect(text(try document.contents(of: "overlay.smil")) == overlay.replacingOccurrences(of: "one.xhtml", with: "new.xhtml"))
        #expect(try document.deleteSpineItem(document.spine.items[0]).map(\.href) == ["new.xhtml", "new.xhtml#p"])
    }

    @Test func theNCXIsTheOneTheSpineNames() throws {
        let ncx = #"<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><navMap/></ncx>"#
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one"], ncx: ncx))
        let opf = text(try document.contents(of: "content.opf"))
        let other = #"<item id="other" href="other.ncx" media-type="application/x-dtbncx+xml"/>"#
        try document.replaceContents(of: "content.opf", with: Data(opf.replacingOccurrences(of: "<manifest>", with: "<manifest>\(other)").utf8))
        #expect(document.navigation.ncx?.id == "ncx")
        try document.replaceContents(of: "content.opf", with: Data(
            opf.replacingOccurrences(of: "<manifest>", with: "<manifest>\(other)").replacingOccurrences(of: " toc=\"ncx\"", with: "").utf8))
        #expect(document.navigation.ncx?.id == "other")
    }

    @Test func aReferenceInAnHrefIsReadBeforeItIsRewritten() throws {
        let page = #"<html xmlns="http://www.w3.org/1999/xhtml"><body><a href="o&#x6E;e.xhtml#d">a</a> <a href="one.xhtml&#x23;h">b</a> <a href="one.xhtml?a=1&amp;b=2">c</a></body></html>"#
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"], contents: ["two": page]))
        try document.renameSpineItem(document.spine.items[0], to: "new")
        #expect(text(try document.contents(of: "two.xhtml")) == #"<html xmlns="http://www.w3.org/1999/xhtml"><body><a href="new.xhtml#d">a</a> <a href="new.xhtml&#x23;h">b</a> <a href="new.xhtml?a=1&amp;b=2">c</a></body></html>"#)
    }

    @Test(arguments: [(bom: true, bigEndian: false), (bom: false, bigEndian: false), (bom: true, bigEndian: true), (bom: false, bigEndian: true)])
    func aLinkInUTF16IsRewrittenInUTF16(_ form: (bom: Bool, bigEndian: Bool)) throws {
        func encode(_ text: String) -> Data {
            var data = Data(form.bom ? (form.bigEndian ? [0xFE, 0xFF] : [0xFF, 0xFE]) : [])
            for unit in text.utf16 {
                let (high, low) = (UInt8(unit >> 8), UInt8(unit & 0xFF))
                data.append(contentsOf: form.bigEndian ? [high, low] : [low, high])
            }
            return data
        }
        let markup = "<?xml version=\"1.0\" encoding=\"UTF-16\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><a href=\"one.xhtml\">一</a></body></html>"
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"], data: ["two": encode(markup)]))
        try document.renameSpineItem(document.spine.items[0], to: "第一")
        let rewritten = markup.replacingOccurrences(of: "one.xhtml", with: "%E7%AC%AC%E4%B8%80.xhtml")
        #expect(try document.contents(of: "two.xhtml") == encode(rewritten), "\(form)")
    }

    @Test func onlyStartTagsAreRewritten() throws {
        let page = """
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>
            <!-- 1 > 0 <a href="one.xhtml">old</a> -->
            <p>Write <code>href="one.xhtml"</code> to link.</p>
            <![CDATA[ <a href="one.xhtml"> ]]>
            <a title='x > y' href = 'one.xhtml?q=1&amp;r=2#top'>one</a> <a href="#local">here</a> <a href="./one.xhtml">dot</a>
            </body></html>
            """
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"], contents: ["two": page]))
        try document.renameSpineItem(document.spine.items[0], to: "first")
        let expected = page.replacingOccurrences(of: "'one.xhtml?q=1&amp;r=2#top'", with: "'first.xhtml?q=1&amp;r=2#top'")
            .replacingOccurrences(of: "\"./one.xhtml\"", with: "\"./first.xhtml\"")
        #expect(text(try document.contents(of: "two.xhtml")) == expected)
    }

    @Test func guideReferencesFollowARenameAndGoWithADelete() throws {
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"], guide: ["one", "two"]))
        try document.renameSpineItem(document.spine.items[0], to: "first")
        var opf = text(try document.contents(of: "content.opf"))
        #expect(opf.contains(#"<reference type="text" title="one" href="first.xhtml#start"/>"#))
        try document.deleteSpineItem(document.spine.items[0])
        opf = text(try document.contents(of: "content.opf"))
        #expect(!opf.contains("first.xhtml"))
        #expect(opf.contains(#"    <reference type="text" title="two" href="two.xhtml#start"/>\#n  </guide>"#), "\(opf)")
    }

    @Test func aRewrittenLinkIsRelativeToTheFileThatHoldsIt() throws {
        var document = try Fixtures.open("epub2-opf-in-subfolder")
        let item = try #require(document.spine.items.first { $0.item.id == "chapter" })
        try document.renameSpineItem(item, to: "loomings")
        let opf = text(try document.contents(of: document.packagePath))
        #expect(opf.contains(#"href="../text/loomings.xhtml""#))
        // The NCX's link names book/chapter.xhtml, which isn't this file, so it stays as it was.
        #expect(try document.contents(of: "book/toc.ncx") == ArchiveReader(contentsOf: Fixtures.url("epub2-opf-in-subfolder")).data(for: "book/toc.ncx"))
    }

    @Test func renamingToTheSameNameChangesNothing() throws {
        var document = try Fixtures.open("epub3-minimal")
        let before = try ArchiveReader(contentsOf: save(document)).entries.map(\.path)
        try document.renameSpineItem(document.spine.items[0], to: "chapter")
        #expect(document.entries == (try EPUBDocument(contentsOf: Fixtures.url("epub3-minimal"))).entries)
        #expect(try ArchiveReader(contentsOf: save(document)).entries.map(\.path) == before)
    }

    // MARK: Names

    @Test(arguments: [
        ("", FileNameProblem.empty),
        ("a/b", .disallowedCharacter("/")),
        ("a\\b", .disallowedCharacter("\\")),
        ("a:b", .disallowedCharacter(":")),
        ("a?b", .disallowedCharacter("?")),
        ("a\u{7}b", .disallowedCharacter("\u{7}")),
        ("a\u{85}b", .disallowedCharacter("\u{85}")),
        ("a\u{E000}b", .disallowedCharacter("\u{E000}")),
        ("a\(scalar(0xFDD0))b", .disallowedCharacter(Character(scalar(0xFDD0)))),
        ("a\(scalar(0xFFFE))b", .disallowedCharacter(Character(scalar(0xFFFE)))),
        ("a\u{FFF9}b", .disallowedCharacter("\u{FFF9}")),
        ("a\u{E0041}b", .disallowedCharacter("\u{E0041}")),
        ("a\u{10FFFD}b", .disallowedCharacter("\u{10FFFD}")),
        ("name.", .endsWithDot),
        (String(repeating: "あ", count: 84) + "ab", .tooLong),
        ("Other", .taken),
        ("OTHER", .taken),
        ("cafe\u{301}", .taken),
        ("CAF\u{C9}", .taken),
    ])
    func invalidNamesAreRefused(_ name: String, _ problem: FileNameProblem) throws {
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "other", "caf\u{E9}"]))
        #expect(throws: EPUBError.invalidFileName(problem)) { try document.renameSpineItem(document.spine.items[0], to: name) }
        #expect(document.entries.contains("one.xhtml"))
    }

    @Test func aNameJustUnderTheLimitAndAChangeOfCaseAreAllowed() throws {
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"]))
        let name = String(repeating: "a", count: 255 - ".xhtml".utf8.count)
        let renamed = try document.renameSpineItem(document.spine.items[0], to: name)
        #expect(renamed.item.path == "\(name).xhtml")
        let again = try document.renameSpineItem(document.spine.items[1], to: "TWO")
        #expect(again.item.path == "TWO.xhtml")
    }

    // MARK: Delete

    @Test(arguments: Fixtures.books)
    func deletingAFileRemovesItAndItsTableOfContentsEntries(_ name: String) throws {
        var document = try Fixtures.open(name)
        let item = try #require(ordinary(document).first)
        let path = try #require(item.item.path)
        // Most fixtures hold one file, which can't be deleted, so each gets a second.
        try document.addSpineItem(after: item)
        let navigation = [document.navigation.document, document.navigation.ncx].compactMap { $0?.path }
        let before = try Dictionary(uniqueKeysWithValues: ([document.packagePath] + navigation).map { ($0, text(try document.contents(of: $0))) })
        let broken = try document.deleteSpineItem(item)
        #expect(!document.spine.items.contains { $0.item.id == item.item.id })
        #expect(!document.manifest.contains { $0.id == item.item.id })
        #expect(!document.entries.contains(path))

        let saved = try save(document)
        let reopened = try EPUBDocument(contentsOf: saved)
        let remaining = try links(reopened).filter { $0.target == path }
        #expect(remaining.allSatisfy { !navigation.contains($0.holder) && $0.holder != reopened.packagePath }, "\(remaining)")
        #expect(Set(broken.map(\.path)) == Set(remaining.map(\.holder)), "\(name)")
        #expect(broken.count == remaining.count)
        try expectUnchanged(Fixtures.url(name), saved, except: Set([document.packagePath, path] + navigation), name)

        // In the files it does change, only the removed elements differ.
        let id = item.item.id, file = path.split(separator: "/").last!
        let removed = try Regex(#"\s*<(?:\w+:)?(?:item\b[^>]*\bid="\#(id)"|itemref\b[^>]*\bidref="\#(id)"|reference\b[^>]*\bhref="[^"]*\#(file)(?:#[^"]*)?")[^>]*>"#)
        let entry = try Regex(#"(?:\r?\n[ \t]*)?<li>\s*<a [^>]*href="\#(file)(?:#[^"]*)?"[^>]*>[^<]*</a>\s*</li>|(?:\r?\n[ \t]*)?<navPoint\b[^>]*>\s*<navLabel>\s*<text>[^<]*</text>\s*</navLabel>\s*<content src="\#(file)(?:#[^"]*)?"\s*/>\s*</navPoint>"#)
        let opf = try document.contents(of: document.packagePath)
        #expect(withoutElements(text(opf), removed) == withoutElements(before[document.packagePath]!, removed), "\(name)")
        for toc in navigation where document.entries.contains(toc) {
            // The NCX in book/ names a file of the same name elsewhere, so it keeps every byte.
            let expected = toc.hasPrefix("book/") ? before[toc]! : before[toc]!.replacing(entry, with: "")
            #expect(try text(document.contents(of: toc)) == expected, "\(name): \(toc)")
        }
    }

    @Test func childrenOfADeletedTableOfContentsEntryMoveUp() throws {
        let nav = """
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head><body>
            <nav epub:type="toc"><ol>
              <li><a href="one.xhtml">One</a>
                <ol>
                  <li><a href="two.xhtml">Two</a></li>
                  <li><a href="one.xhtml#later">Later in one</a></li>
                  <li><a href="three.xhtml">Three</a></li>
                </ol>
              </li>
              <li><a href="four.xhtml">Four</a></li>
            </ol></nav>
            </body></html>
            """
        let ncx = """
            <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><navMap>
              <navPoint id="n1"><navLabel><text>One</text></navLabel><content src="one.xhtml"/>
                <navPoint id="n2"><navLabel><text>Two</text></navLabel><content src="two.xhtml"/></navPoint>
              </navPoint>
              <navPoint id="n4"><navLabel><text>Four</text></navLabel><content src="four.xhtml"/></navPoint>
            </navMap></ncx>
            """
        let four = #"<html xmlns="http://www.w3.org/1999/xhtml"><body><p>See <a href="one.xhtml#p">one</a>.</p></body></html>"#
        var document = try EPUBDocument(contentsOf: Books.make(
            files: ["one", "two", "three", "four"], contents: ["four": four], nav: nav, ncx: ncx))
        let broken = try document.deleteSpineItem(document.spine.items[0])
        #expect(broken == [BrokenLink(path: "four.xhtml", line: 1, column: 60, href: "one.xhtml#p")])

        let newNav = text(try document.contents(of: "nav.xhtml"))
        #expect(!newNav.contains("one.xhtml"))
        #expect(newNav.contains(#"<li><a href="two.xhtml">Two</a></li>"#))
        #expect(newNav.matches(of: /<ol>/).count == 1, "\(newNav)")
        #expect(XMLWellFormed(newNav))
        let newNCX = text(try document.contents(of: "toc.ncx"))
        #expect(!newNCX.contains("one.xhtml"))
        #expect(newNCX.contains(#"<navPoint id="n2">"#))
        #expect(!newNCX.contains(#"id="n1""#))
        #expect(XMLWellFormed(newNCX))
    }

    @Test func anEmptyListTheNavArrivedWithStays() throws {
        let nav = """
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>
            <body><nav epub:type="toc"><ol><li><a href="one.xhtml">One</a><ol></ol></li></ol></nav></body></html>
            """
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"], nav: nav))
        try document.deleteSpineItem(document.spine.items[1])
        #expect(text(try document.contents(of: "nav.xhtml")) == nav)
    }

    @Test func theLastFileAndTheNavDocumentCannotBeDeleted() throws {
        var single = try EPUBDocument(contentsOf: Books.make(files: ["one"]))
        #expect(throws: EPUBError.lastSpineItem) { try single.deleteSpineItem(single.spine.items[0]) }

        var withNav = try EPUBDocument(contentsOf: Books.make(files: ["one"], navInSpine: true, nav: Books.nav))
        let nav = try #require(withNav.spine.items.first { $0.item.properties.contains("nav") })
        #expect(throws: EPUBError.navigationDocument) { try withNav.deleteSpineItem(nav) }
    }

    // MARK: A malformed package

    @Test func fileOperationsWaitForAPackageThatReads() throws {
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"]))
        let item = document.spine.items[0]
        try document.replaceContents(of: document.packagePath, with: Data("<package>\n<manifest>".utf8))
        guard case let .malformed(problem, _) = document.package else { Issue.record("\(document.package)"); return }
        let refusal = EPUBError.packageMalformed(line: problem.line, column: problem.column)
        #expect(throws: refusal) { try document.moveSpineItem(item, to: 1) }
        #expect(throws: refusal) { try document.addSpineItem(after: item) }
        #expect(throws: refusal) { try document.renameSpineItem(item, to: "first") }
        #expect(throws: refusal) { try document.deleteSpineItem(item) }
    }

    @Test func anItemNotInTheReadingOrderIsRefused() throws {
        var document = try EPUBDocument(contentsOf: Books.make(files: ["one", "two"]))
        let item = document.spine.items[0]
        try document.deleteSpineItem(item)
        #expect(throws: EPUBError.notInSpine("one")) { try document.renameSpineItem(item, to: "x") }
    }

    // MARK: Undo

    @Test func anEarlierValueKeepsTheBookAsItWas() throws {
        let opened = try Fixtures.open("epub3-reflowable")
        var edited = opened
        let item = try #require(ordinary(edited).first)
        _ = try edited.renameSpineItem(item, to: "renamed")
        _ = try edited.addSpineItem(after: edited.spine.items[0])
        try edited.moveSpineItem(edited.spine.items[0], to: edited.spine.items.count - 1)
        try edited.deleteSpineItem(try #require(ordinary(edited).last))
        try expectUnchanged(Fixtures.url("epub3-reflowable"), save(opened), except: [], "earlier value")
    }
}

/// A scalar Swift literals can't spell, such as a noncharacter.
func scalar(_ value: UInt32) -> String { String(Character(Unicode.Scalar(value)!)) }

/// Whether Foundation's XML parser reads `text`.
func XMLWellFormed(_ text: String) -> Bool { (try? XMLDocument(data: Data(text.utf8))) != nil }

/// Small EPUB 3 books built at test time.
enum Books {
    static let nav = """
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>
        <body><nav epub:type="toc"><ol><li><a href="one.xhtml">One</a></li></ol></nav></body></html>
        """

    static let container = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """

    /// A book whose reading order is `files`, each `<name>.xhtml` with id `<name>` lowercased, holding `contents`, or
    /// `data`, or a small page. A nav document and an NCX are added when given, and the nav goes in the reading order
    /// first when `navInSpine`.
    static func make(files: [String], contents: [String: String] = [:], data: [String: Data] = [:], navInSpine: Bool = false,
                     nav: String? = nil, ncx: String? = nil, guide: [String] = [], overlay: String? = nil,
                     missing: Set<String> = []) throws -> URL {
        let references = guide.map { #"<reference type="text" title="\#($0)" href="\#($0).xhtml#start"/>"# }
        var items = files.map { #"<item id="\#($0.lowercased().precomposedStringWithCanonicalMapping)" href="\#($0).xhtml" media-type="application/xhtml+xml"/>"# }
        var itemrefs = files.map { #"<itemref idref="\#($0.lowercased().precomposedStringWithCanonicalMapping)"/>"# }
        if nav != nil {
            items.append(#"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#)
            if navInSpine { itemrefs.insert(#"<itemref idref="nav"/>"#, at: 0) }
        }
        if ncx != nil { items.append(#"<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>"#) }
        if overlay != nil { items.append(#"<item id="overlay" href="overlay.smil" media-type="application/smil+xml"/>"#) }
        let opf = """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-0000000000fe</dc:identifier>
                <dc:title>Test</dc:title>
                <dc:language>en</dc:language>
              </metadata>
              <manifest>
                \(items.joined(separator: "\n    "))
              </manifest>
              <spine\(ncx != nil ? #" toc="ncx""# : "")>
                \(itemrefs.joined(separator: "\n    "))
              </spine>\(guide.isEmpty ? "" : "\n  <guide>\n    " + references.joined(separator: "\n    ") + "\n  </guide>")
            </package>
            """
        var archive = [
            ArchiveItem(path: "mimetype", contents: Data("application/epub+zip".utf8), method: .stored),
            ArchiveItem(path: "META-INF/container.xml", contents: Data(container.utf8), method: .deflated),
            ArchiveItem(path: "content.opf", contents: Data(opf.utf8), method: .deflated),
        ]
        if let overlay { archive.append(ArchiveItem(path: "overlay.smil", contents: Data(overlay.utf8), method: .deflated)) }
        for file in files where !missing.contains(file) {
            let page = #"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>\#(file)</title></head><body><p id="p">\#(file)</p></body></html>"#
            archive.append(ArchiveItem(path: "\(file).xhtml", contents: data[file] ?? Data((contents[file] ?? page).utf8), method: .deflated))
        }
        if let nav { archive.append(ArchiveItem(path: "nav.xhtml", contents: Data(nav.utf8), method: .deflated)) }
        if let ncx { archive.append(ArchiveItem(path: "toc.ncx", contents: Data(ncx.utf8), method: .deflated)) }
        let url = try temporaryURL("source.epub")
        try ArchiveWriter.write(archive, to: url)
        return url
    }
}
