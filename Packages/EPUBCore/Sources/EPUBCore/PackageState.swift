/// What EPUBCore reads from a package document.
public struct Package: Sendable, Hashable {
    public let version: EPUBVersion
    public let manifest: [ManifestItem]
    public let spine: Spine
    public let coverItem: ManifestItem?
    public let navigation: Navigation

    public init(version: EPUBVersion, manifest: [ManifestItem], spine: Spine, coverItem: ManifestItem?,
                navigation: Navigation = Navigation(document: nil, ncx: nil)) {
        self.version = version
        self.manifest = manifest
        self.spine = spine
        self.coverItem = coverItem
        self.navigation = navigation
    }
}

/// The book's table of contents files: an EPUB 3 nav document, an EPUB 2 NCX, or both.
public struct Navigation: Sendable, Hashable {
    /// The manifest item with the `nav` property.
    public let document: ManifestItem?
    /// The item the spine's `toc` attribute names, else the first NCX in the manifest.
    public let ncx: ManifestItem?

    public init(document: ManifestItem?, ncx: ManifestItem?) {
        self.document = document
        self.ncx = ncx
    }
}

/// The working copy accepts any bytes for its package document, since the editor commits text while the user types.
public enum PackageState: Sendable, Hashable {
    case parsed(Package)
    /// The package document's bytes don't read as a package. What EPUBCore reads stays as it last did.
    case malformed(SaveProblem, lastGood: Package)
}
