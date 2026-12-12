/// Something in the working copy that would make a book other readers reject, so saving it is blocked.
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

/// What EPUBCore reads from a package document.
public struct Package: Sendable, Hashable {
    public let version: EPUBVersion
    public let manifest: [ManifestItem]
    public let spine: Spine
    public let coverItem: ManifestItem?

    public init(version: EPUBVersion, manifest: [ManifestItem], spine: Spine, coverItem: ManifestItem?) {
        self.version = version
        self.manifest = manifest
        self.spine = spine
        self.coverItem = coverItem
    }
}

/// The working copy accepts any bytes for its package document, since the editor commits text while the user types.
public enum PackageState: Sendable, Hashable {
    case parsed(Package)
    /// The package document's bytes don't read as a package. What EPUBCore reads stays as it last did.
    case malformed(SaveProblem, lastGood: Package)
}
