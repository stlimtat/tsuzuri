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
