import Foundation

/// Something in the working copy that would make a book reading systems reject, so saving it is blocked.
public struct SaveProblem: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// An edited XHTML, OPF, NCX or nav file is not well-formed XML.
        case notWellFormed
        /// A manifest item's href names no entry.
        case missingFile
        /// A reading-order itemref's idref names no manifest item.
        case unknownSpineItem
        /// The package document is well-formed but is no longer a package EPUBCore can read.
        case packageUnreadable
        /// The package no longer gives the key the book's obfuscated fonts are obfuscated with: the unique identifier
        /// for IDPF obfuscation, a UUID identifier for Adobe's. No reading system could show them.
        case obfuscatedFontsLostKey
    }

    public let kind: Kind
    /// The entry to fix: the edited file, or the package document for the other kinds.
    public let path: String
    /// 1-based. A column counts characters.
    public let line: Int
    public let column: Int
    /// For logs and as detail under a localized summary; branch on `kind`, not on this.
    public let message: String

    public init(kind: Kind, path: String, line: Int, column: Int, message: String) {
        self.kind = kind
        self.path = path
        self.line = line
        self.column = column
        self.message = message
    }
}

extension SaveProblem {
    /// Where libxml2 first finds `data` not well-formed, or nil when it is well-formed. A content document must also
    /// be namespace-well-formed, since reading systems read XHTML with namespaces; a package document need not,
    /// since EPUB 2 packages often write `opf:` attributes without declaring the prefix and EPUBCore reads them.
    init?(notWellFormed data: Data, at path: String, isPackage: Bool = false) {
        guard let error = XML.wellFormednessError(data, namespaces: !isPackage) else { return nil }
        self.init(kind: .notWellFormed, path: path, line: error.line, column: error.column, message: error.message)
    }
}
