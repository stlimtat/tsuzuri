import Foundation
import TreeSitter
import TreeSitterCSS
import TreeSitterHTML
import TreeSitterXML

/// The grammar the code editor highlights a file with (#53): HTML for XHTML and nav documents, CSS for stylesheets, and
/// XML for the package document and the NCX. The grammars are vendored; their queries are in `Grammars`.
public enum CodeLanguage: String, CaseIterable, Sendable {
    case html, css, xml

    /// The language of a file with `mediaType`; nil for a file the editor shows as plain text.
    public init?(mediaType: String) {
        switch mediaType {
        case "application/xhtml+xml": self = .html
        case "text/css": self = .css
        case "application/oebps-package+xml", "application/x-dtbncx+xml": self = .xml
        default: return nil
        }
    }

    /// The grammar, as Tree-sitter reads it.
    var grammar: UnsafePointer<TSLanguage> {
        let grammar = switch self {
        case .html: tree_sitter_html()
        case .css: tree_sitter_css()
        case .xml: tree_sitter_xml()
        }
        // Each grammar's header declares the type on its own; it is Tree-sitter's.
        return UnsafePointer(OpaquePointer(grammar!))
    }

    /// The query that names what each node is highlighted as.
    var highlightsQuery: String { query("highlights")! }
    /// The query that finds text in another language: CSS in an XHTML `<style>`.
    var injectionsQuery: String? { query("injections") }

    /// The UTF-16 range of the 1-based `line` of `text`, without its line feed; nil past the last line. The lines are
    /// those `SaveProblem` and the preview number.
    public static func range(ofLine line: Int, in text: String) -> NSRange? {
        guard line >= 1 else { return nil }
        let text = text as NSString
        // Literally: otherwise a combining mark that starts a line hides the line feed before it.
        var start = 0
        for _ in 1..<line {
            let next = text.range(of: "\n", options: .literal, range: NSRange(location: start, length: text.length - start))
            guard next.location != NSNotFound else { return nil }
            start = next.upperBound
        }
        let end = text.range(of: "\n", options: .literal, range: NSRange(location: start, length: text.length - start))
        return NSRange(location: start, length: (end.location == NSNotFound ? text.length : end.location) - start)
    }

    private func query(_ kind: String) -> String? {
        Bundle.module.url(forResource: "\(rawValue)-\(kind)", withExtension: "scm", subdirectory: "Grammars")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}

/// What a highlight name from the grammars' queries is shown as. Names are dotted, most general first, such as
/// `punctuation.bracket`; a name the editor has no style for shows as plain text.
public enum HighlightStyle: CaseIterable, Sendable {
    case tag, attribute, string, comment, keyword, property, constant, type, punctuation, error

    public init?(highlightName name: String) {
        if name == "tag.error" || name == "error" { self = .error; return }
        switch name.split(separator: ".").first {
        case "tag": self = .tag
        case "attribute": self = .attribute
        case "string": self = .string
        case "markup" where name == "markup.link": self = .string
        case "comment": self = .comment
        case "keyword", "operator": self = .keyword
        case "property", "variable", "label": self = .property
        case "constant", "number", "boolean": self = .constant
        case "type", "namespace", "function": self = .type
        case "punctuation": self = .punctuation
        default: return nil
        }
    }
}
