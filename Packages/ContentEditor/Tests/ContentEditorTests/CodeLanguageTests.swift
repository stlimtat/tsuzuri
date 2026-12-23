@testable import ContentEditor
import EPUBCore
import Foundation
import Testing
import TreeSitter

/// #67: the vendored grammars load in the Tree-sitter Runestone 0.5.2 uses, parse real books' files, and their queries
/// compile and are styled.
@Suite struct CodeLanguageTests {
    @Test func eachFileTheEditorOpensHasItsLanguage() {
        #expect(CodeLanguage(mediaType: "application/xhtml+xml") == .html)
        #expect(CodeLanguage(mediaType: "text/css") == .css)
        #expect(CodeLanguage(mediaType: "application/oebps-package+xml") == .xml)
        #expect(CodeLanguage(mediaType: "application/x-dtbncx+xml") == .xml)
        #expect(CodeLanguage(mediaType: "image/svg+xml") == nil)
    }

    /// Tree-sitter refuses a grammar generated for an ABI it doesn't read: CSS was generated again for ABI 14.
    @Test(arguments: CodeLanguage.allCases)
    func theGrammarLoadsInRunestonesTreeSitter(_ language: CodeLanguage) {
        let version = ts_language_version(language.grammar)
        #expect((UInt32(TREE_SITTER_MIN_COMPATIBLE_LANGUAGE_VERSION)...UInt32(TREE_SITTER_LANGUAGE_VERSION)).contains(version))
        let parser = ts_parser_new()
        defer { ts_parser_delete(parser) }
        #expect(ts_parser_set_language(parser, language.grammar))
    }

    @Test(arguments: CodeLanguage.allCases)
    func theQueriesCompileAndEveryNameIsStyledOrPlainOnPurpose(_ language: CodeLanguage) throws {
        for source in [language.highlightsQuery, language.injectionsQuery].compactMap(\.self) {
            var offset: UInt32 = 0
            var error = TSQueryErrorNone
            let query = source.withCString { ts_query_new(language.grammar, $0, UInt32(strlen($0)), &offset, &error) }
            defer { ts_query_delete(query) }
            #expect(query != nil && error == TSQueryErrorNone, "\(language) query fails at byte \(offset)")
            guard let query, source == language.highlightsQuery else { continue }
            let plain: Set = ["markup", "markup.heading", "markup.raw", "embedded"]
            for index in 0..<ts_query_capture_count(query) {
                var length: UInt32 = 0
                let name = String(cString: ts_query_capture_name_for_id(query, index, &length))
                #expect(HighlightStyle(highlightName: name) != nil || plain.contains(name), "\(language): \(name)")
            }
        }
    }

    /// The fixtures' own files, which reading systems take, parse without an error node, but for XHTML's XML declaration:
    /// the HTML grammar doesn't know it, and the editor shows that one line unhighlighted.
    @Test func realBooksFilesParseWithoutErrors() throws {
        var checked: Set<CodeLanguage> = []
        for name in ["epub3-minimal", "epub2-minimal", "epub3-calibre"] {
            let document = try Fixture.open(name)
            let files = [(document.packagePath, "application/oebps-package+xml")]
                + document.manifest.compactMap { item in item.path.map { ($0, item.mediaType) } }
            for (path, mediaType) in files {
                guard let language = CodeLanguage(mediaType: mediaType) else { continue }
                let bytes = try document.contents(of: path)
                var text = try #require(String(data: bytes, encoding: .utf8))
                if language == .html, text.hasPrefix("<?xml"), let end = text.range(of: "?>") {
                    let declaration = text.startIndex..<end.upperBound
                    let error = try #require(errorRows(in: text, language).first)
                    #expect(error == 0, "the error is the declaration's")
                    text.replaceSubrange(declaration, with: String(repeating: " ", count: text[declaration].count))
                }
                parse(text, language) { root in
                    let sexp = ts_node_string(root).map { String(cString: $0) } ?? ""
                    #expect(!ts_node_has_error(root), "\(name): \(path): \(sexp.prefix(400))")
                }
                checked.insert(language)
            }
        }
        #expect(checked == Set(CodeLanguage.allCases))
    }

    /// The rows that error nodes start on.
    private func errorRows(in text: String, _ language: CodeLanguage) -> [UInt32] {
        var rows: [UInt32] = []
        func visit(_ node: TSNode) {
            if ts_node_is_error(node) || ts_node_is_missing(node) { rows.append(ts_node_start_point(node).row) }
            for index in 0..<ts_node_child_count(node) { visit(ts_node_child(node, index)) }
        }
        parse(text, language, visit)
        return rows
    }

    /// Parses `text` with the language's grammar and hands `body` the tree's root.
    private func parse(_ text: String, _ language: CodeLanguage, _ body: (TSNode) -> Void) {
        let parser = ts_parser_new()
        defer { ts_parser_delete(parser) }
        ts_parser_set_language(parser, language.grammar)
        let tree = text.withCString { ts_parser_parse_string(parser, nil, $0, UInt32(strlen($0))) }
        defer { ts_tree_delete(tree) }
        body(ts_tree_root_node(tree))
    }

    /// The editor marks the line a problem names: line feeds count, as libxml2 counts them, in UTF-16 as UIKit does.
    @Test func aLineIsFoundByNumber() {
        let text = "<a>\n  <b>猫😀</b>\n\n</a>"
        #expect(CodeLanguage.range(ofLine: 1, in: text) == NSRange(location: 0, length: 3))
        #expect(CodeLanguage.range(ofLine: 2, in: text) == NSRange(location: 4, length: 12))
        #expect(CodeLanguage.range(ofLine: 3, in: text) == NSRange(location: 17, length: 0))
        #expect(CodeLanguage.range(ofLine: 4, in: text) == NSRange(location: 18, length: 4))
        #expect(CodeLanguage.range(ofLine: 5, in: text) == nil)
        #expect(CodeLanguage.range(ofLine: 0, in: text) == nil)
        #expect(CodeLanguage.range(ofLine: 1, in: "") == NSRange(location: 0, length: 0))
        // Review #68: a combining mark that starts a line doesn't hide the line feed before it.
        let marked = "a\n\u{301}b\nc"
        #expect(CodeLanguage.range(ofLine: 2, in: marked) == NSRange(location: 2, length: 2))
        #expect(CodeLanguage.range(ofLine: 3, in: marked) == NSRange(location: 5, length: 1))
    }

    @Test func aBrokenTagIsAnErrorTheEditorShows() {
        #expect(HighlightStyle(highlightName: "tag.error") == .error)
        #expect(HighlightStyle(highlightName: "punctuation.bracket") == .punctuation)
        #expect(HighlightStyle(highlightName: "markup.heading") == nil)
    }
}
