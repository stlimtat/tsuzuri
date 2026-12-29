import Archive
import Foundation

/// An EPUB 2 or 3 file opened read-only from untrusted input, as a working copy: its metadata and the bytes of its
/// package document and manifest files can be replaced, and it saves to a new file. Unchanged entries are read from
/// the source file when needed. Every edit makes a new value, so keeping an earlier value keeps the earlier book.
public struct EPUBDocument: Sendable {
    /// As opened, or as last replaced by `replaceMetadata(with:)` or by new package bytes that read as a package.
    public internal(set) var metadata: BookMetadata
    /// The package as the package document last read: new bytes that don't read as a package leave it as it was.
    public internal(set) var package: PackageState
    /// The package document's path in the archive.
    public let packagePath: String

    public var version: EPUBVersion { current.version }
    /// In package order. A metadata edit shows in the saved file and in `contents(of:)`, not here, until the package
    /// document's bytes are replaced.
    public var manifest: [ManifestItem] { current.manifest }
    public var spine: Spine { current.spine }
    /// Like `manifest`.
    public var coverItem: ManifestItem? { current.coverItem }
    /// Like `manifest`.
    public var navigation: Navigation { current.navigation }

    /// The entry paths in archive order, followed by entries the working copy added.
    public var entries: [String] {
        guard let cover = revision.cover, !order.contains(cover.path) else { return order }
        return order + [cover.path]
    }

    private let source: URL
    private let archive: ArchiveReader
    private let obfuscatedFonts: [String: FontObfuscation]
    /// The package document's bytes as opened, and the problems it arrived with, which never block a save.
    private let opened: Data
    private let openedProblems: Set<String>
    /// What metadata edits rewrite: the package as opened, or as its bytes last read as a package.
    var base: PackageDocument
    /// `base` with the metadata edits since, which saving writes.
    var revision: PackageRevision
    /// Package bytes that don't read as a package, while they are the package document's.
    private var malformedBytes: Data?
    var order: [String]
    /// The source entry each entry's unreplaced bytes and compression come from, by path: itself, unless renamed.
    /// Entries the working copy added have none.
    var sources: [String: String]
    /// Entries whose bytes the working copy replaced or added, by path.
    var replaced: [String: Data] = [:]
    /// The compression of entries the working copy added.
    var addedMethods: [String: CompressionMethod] = [:]
    /// Files that arrived not well-formed and that only file operations changed, rewriting their links: saving
    /// doesn't check them until their bytes are replaced with others.
    var inheritedMalformed: Set<String> = []
    /// The key each obfuscated font's bytes carry, for fonts that have one. A font whose book gave it no key is never
    /// rekeyed, since readers can show it as it is.
    private var fontKeys: [String: [UInt8]] = [:]
    /// The package as saving writes it gives no key to fonts that have one: those keep theirs, and the save is blocked.
    private var fontsLackingKey: Set<String> = []

    /// Opens the EPUB at `url`, refusing DRM-protected books. Every archive entry is read once under `limits` first,
    /// so a hostile archive fails here rather than on a later read.
    public init(contentsOf url: URL, limits: ArchiveLimits = ArchiveLimits()) throws(EPUBError) {
        let archive: ArchiveReader
        do { archive = try ArchiveReader(contentsOf: url, limits: limits) } catch { throw .archive(error) }
        let paths = Set(archive.entries.map(\.path))
        if paths.contains(DRM.rightsPath) { throw .drmProtected }

        guard paths.contains(Self.containerPath) else { throw .missingContainer }
        let container = try XML.parse(archive.read(Self.containerPath), path: Self.containerPath).root
        let rootfile = container.descendants.first {
            $0.name == "rootfile" && ($0.attribute("media-type") ?? Self.packageMediaType) == Self.packageMediaType
        }
        guard let packagePath = rootfile?.attribute("full-path").flatMap({ resolve($0, from: "") }),
              paths.contains(packagePath) else { throw .missingPackage }
        let package = try PackageDocument(path: packagePath, bytes: archive.read(packagePath))

        var obfuscatedFonts: [String: FontObfuscation] = [:]
        if paths.contains(DRM.encryptionPath) {
            obfuscatedFonts = try DRM.obfuscatedFonts(encryption: archive.read(DRM.encryptionPath), manifest: package.manifest)
        }

        self.metadata = package.metadata
        self.package = .parsed(package.summary)
        self.packagePath = packagePath
        self.source = url
        self.archive = archive
        self.obfuscatedFonts = obfuscatedFonts
        self.opened = package.bytes
        self.openedProblems = Self.packageProblems(package, entries: paths)
        self.base = package
        for (path, obfuscation) in obfuscatedFonts where paths.contains(path) {
            fontKeys[path] = obfuscation.key(for: package)
        }
        self.revision = PackageRevision(package: package.bytes)
        self.order = archive.entries.map(\.path)
        self.sources = Dictionary(archive.entries.map { ($0.path, $0.path) }) { first, _ in first }
    }

    // MARK: Reading

    /// An entry's current bytes.
    public func contents(of path: String) throws(EPUBError) -> Data {
        guard entries.contains(path) else { throw .archive(.entryNotFound(path)) }
        return try currentBytes(of: path)
    }

    /// Whether the entry at `path` has the same bytes here as in `other`, which an earlier or later value of this
    /// document can be; true when neither has it. An entry neither value replaced isn't read when both were opened
    /// from the same file.
    public func contentsMatch(of path: String, in other: EPUBDocument) -> Bool {
        let (here, there) = (entries.contains(path), other.entries.contains(path))
        guard here, there else { return here == there }
        // A font rekeyed alike in both is the same source bytes under the same change: not read, as fonts can be large.
        if source == other.source, !hasNewBytes(path), !other.hasNewBytes(path), revision.fonts[path] == other.revision.fonts[path] {
            return sources[path] == other.sources[path]
        }
        return (try? currentBytes(of: path)) == (try? other.currentBytes(of: path))
    }

    /// The entry's bytes aren't those of its source entry, or a rekeying of them.
    private func hasNewBytes(_ path: String) -> Bool {
        path == packagePath || replaced[path] != nil || revision.cover?.path == path
    }

    public func data(for item: ManifestItem) throws(EPUBError) -> Data {
        guard let path = item.path else { throw .archive(.entryNotFound(item.href)) }
        return try contents(of: path)
    }

    // MARK: Editing

    /// Replaces the metadata that saving writes, returning the previous value for undo. The value is kept as the saved
    /// book will read it back: text trimmed, with LF line breaks and without characters XML cannot hold, and empty
    /// values dropped. Metadata edits rewrite the package document as it last read as a package.
    @discardableResult
    public mutating func replaceMetadata(with metadata: BookMetadata) throws(EPUBError) -> BookMetadata {
        if case let .malformed(problem, _) = package { throw .packageMalformed(line: problem.line, column: problem.column) }
        let metadata = metadata.normalized()
        var revision = try base.revision(for: metadata, paths: Set(order))
        var lacking = fontsLackingKey
        if !fontKeys.isEmpty {
            let revised = revision.package == base.bytes ? base : try PackageDocument(path: packagePath, bytes: revision.package)
            (revision.fonts, lacking) = rekeyings(to: revised)
            // A form edit that takes the key away is refused; one made while package bytes keep it away is not.
            if !lacking.isSubset(of: fontsLackingKey) { throw .obfuscatedFontsNeedUUID }
        }
        self.revision = revision
        fontsLackingKey = lacking
        defer { self.metadata = metadata }
        return self.metadata
    }

    /// Replaces an entry's bytes, refusing `mimetype`, entries under `META-INF/` and entries the manifest doesn't
    /// list. New package document bytes are read again: when they read as a package they become `package` and
    /// `metadata`, and obfuscated fonts take the key the new identifiers give; otherwise `package` is malformed until
    /// they do.
    public mutating func replaceContents(of path: String, with data: Data) throws(EPUBError) {
        let listed = current.manifest.contains { $0.path == path }
        guard path == packagePath || (listed && path != "mimetype" && !path.hasPrefix("META-INF/")) else {
            throw .entryNotEditable(path)
        }
        try settleMetadata()
        guard path == packagePath else {
            if data != (try? currentBytes(of: path)) { inheritedMalformed.remove(path) }
            if !order.contains(path) {
                order.append(path)
                addedMethods[path] = .deflated
            }
            replaced[path] = data
            return
        }
        let package: PackageDocument
        do { package = try PackageDocument(path: path, bytes: data) } catch {
            malformedBytes = data
            self.package = .malformed(Self.problem(reading: data, at: path, error), lastGood: current)
            return
        }
        try adopt(package)
    }

    /// Makes `package`, which read as one, the package document, rekeying obfuscated fonts for its identifiers.
    mutating func adopt(_ package: PackageDocument) throws(EPUBError) {
        let (rekeyings, lacking) = rekeyings(to: package)
        // All or none, so a read that fails partway leaves no font with a key `fontKeys` doesn't record.
        var rekeyed: [String: Data] = [:]
        for (font, rekey) in rekeyings { rekeyed[font] = rekey(try currentBytes(of: font)) }
        replaced.merge(rekeyed) { $1 }
        updateFontKeys(for: package)
        fontsLackingKey = lacking
        base = package
        revision = PackageRevision(package: package.bytes)
        malformedBytes = nil
        metadata = package.metadata
        self.package = .parsed(package.summary)
    }

    // MARK: Saving

    /// What blocks a save. Only package documents, XHTML (nav documents included) and NCX files whose bytes differ
    /// from the source are checked for well-formedness, so a book that arrived with a malformed file can still be
    /// saved, also once a rename or delete rewrote its links; so can one whose package arrived listing missing files
    /// or items.
    public func saveProblems() -> [SaveProblem] {
        var problems: [SaveProblem] = []
        for path in entries where path != packagePath && !inheritedMalformed.contains(path)
            && Self.checkedTypes.contains(mediaType(of: path) ?? "") {
            guard let bytes = replaced[path], bytes != sourceBytes(of: path) else { continue }
            if let problem = markupProblem(in: bytes, at: path) { problems.append(problem) }
        }
        if case let .malformed(problem, _) = package { return problems + [problem] }
        if !fontsLackingKey.isEmpty {
            let adobe = fontsLackingKey.contains { obfuscatedFonts[$0] == .adobe }
            let message = adobe
                ? "This book’s fonts are obfuscated with a key made from a UUID identifier, and the package no longer has one."
                : "This book’s fonts are obfuscated with a key made from the package’s unique identifier, which it no longer names."
            let package = (try? PackageDocument(path: packagePath, bytes: revision.package)) ?? base
            problems.append(problem(.obfuscatedFontsLostKey, at: package.root, in: package, message))
        }
        guard revision.package != opened else { return problems }
        if let problem = markupProblem(in: revision.package, at: packagePath) { return problems + [problem] }
        let package = (try? PackageDocument(path: packagePath, bytes: revision.package)) ?? base
        for (element, path) in package.itemsWithoutEntries(Set(entries)) where !openedProblems.contains("item:\(path)") {
            problems.append(problem(.missingFile, at: element, in: package, "The package lists \(path), which the book lacks."))
        }
        for (element, idref) in package.unknownItemrefs where !openedProblems.contains("itemref:\(idref)") {
            problems.append(problem(
                .unknownSpineItem, at: element, in: package, "The reading order names “\(idref)”, which no manifest item has."))
        }
        return problems
    }

    /// The first problem in `data` as the markup of the file at `path`, found as `saveProblems` finds it: for the package
    /// document, XHTML (nav documents included) and NCX files. Nil when it is well-formed, and for any other file. The
    /// working copy need not hold `data`, so an editor can check text while it is typed.
    public func markupProblem(in data: Data, at path: String) -> SaveProblem? {
        let isPackage = path == packagePath
        guard isPackage || Self.checkedTypes.contains(mediaType(of: path) ?? "") else { return nil }
        return SaveProblem(notWellFormed: data, at: path, isPackage: isPackage)
    }

    /// Writes the EPUB to a new file at `url`: `mimetype` first and stored (added if the source had none), then every
    /// other entry in `entries` order with its current bytes and its source entry's compression method; the entries
    /// the working copy added are deflated. The package document is byte for byte the last one given but for the metadata that changed, and a new
    /// cover image replaces the cover item's bytes or follows every other entry. When the identifier that keys
    /// obfuscated fonts changed, they are obfuscated with the new key. Directory entries are dropped. Fails with
    /// `saveBlocked`, writing nothing, while `saveProblems()` lists any, and with `destinationIsSource` rather than
    /// replace the opened file. Unchanged entries are copied a piece at a time, so memory use doesn't grow with the book.
    public func save(to url: URL) throws(EPUBError) {
        if let destination = Self.fileIdentifier(url), destination.isEqual(Self.fileIdentifier(source)) {
            throw .destinationIsSource
        }
        let problems = saveProblems()
        guard problems.isEmpty else { throw .saveBlocked(problems) }
        let methods = Dictionary(archive.entries.map { ($0.path, $0.method) }) { first, _ in first }
        let mimetype: ArchiveCopyItem.Contents = methods["mimetype"] == nil
            ? .data(Data("application/epub+zip".utf8)) : .entry("mimetype")
        var items = [ArchiveCopyItem(path: "mimetype", contents: mimetype, method: .stored)]
        for path in entries where path != "mimetype" {
            let method = sources[path].flatMap { methods[$0] } ?? revision.cover.flatMap { $0.path == path ? $0.method : nil }
                ?? addedMethods[path] ?? .deflated
            items.append(ArchiveCopyItem(path: path, contents: try savedContents(of: path), method: method))
        }
        do { try archive.write(items, to: url) } catch { throw .archive(error) }
    }

    /// What saving writes for the entry: the source entry it is copied from, rekeyed if its font's key changed, or the
    /// bytes the working copy holds for it.
    private func savedContents(of path: String) throws(EPUBError) -> ArchiveCopyItem.Contents {
        guard !hasNewBytes(path), let source = sources[path] else { return .data(try currentBytes(of: path)) }
        guard let rekeying = revision.fonts[path] else { return .entry(source) }
        return .entry(source) { rekeying.apply(to: $0, at: $1) }
    }

    // MARK: Internals

    private static let containerPath = "META-INF/container.xml"
    private static let packageMediaType = "application/oebps-package+xml"
    private static let checkedTypes: Set = ["application/xhtml+xml", "application/x-dtbncx+xml"]

    /// What EPUBCore reads from the package, as it last read as one.
    var current: Package {
        switch package {
        case let .parsed(package): package
        case let .malformed(_, lastGood): lastGood
        }
    }

    func mediaType(of path: String) -> String? {
        current.manifest.first { $0.path == path }?.mediaType
    }

    /// The entry's bytes in the working copy, given its bytes in the source: the package document as last given, with
    /// the metadata edits since; a new cover image; bytes the working copy replaced; fonts rekeyed for a new identifier.
    private func current(_ path: String, source: () throws(EPUBError) -> Data) throws(EPUBError) -> Data {
        if path == packagePath { return malformedBytes ?? revision.package }
        if let cover = revision.cover, cover.path == path { return cover.contents }
        let bytes: Data
        if let replaced = replaced[path] { bytes = replaced } else { bytes = try source() }
        return revision.fonts[path].map { $0(bytes) } ?? bytes
    }

    /// The bytes the entry arrived with, or nil when the working copy added it.
    func sourceBytes(of path: String) -> Data? { sources[path].flatMap { try? archive.read($0) } }

    func currentBytes(of path: String) throws(EPUBError) -> Data {
        try current(path) { () throws(EPUBError) in
            guard let source = sources[path] else { throw .archive(.entryNotFound(path)) }
            return try archive.read(source)
        }
    }

    /// Makes the metadata edits since the package bytes were last given part of the working copy, so that bytes given
    /// after them replace theirs: the revised package becomes the base, a new cover image an entry, rekeyed fonts
    /// replaced bytes.
    mutating func settleMetadata() throws(EPUBError) {
        guard revision.package != base.bytes || revision.cover != nil || !revision.fonts.isEmpty else { return }
        for path in revision.fonts.keys {
            replaced[path] = try currentBytes(of: path)
        }
        if let cover = revision.cover {
            if !order.contains(cover.path) {
                order.append(cover.path)
                addedMethods[cover.path] = cover.method
            }
            replaced[cover.path] = cover.contents
        }
        base = try PackageDocument(path: packagePath, bytes: revision.package)
        updateFontKeys(for: base)
        revision = PackageRevision(package: base.bytes)
    }

    /// What rekeys each font that has a key to the key `package` gives it, and whether `package` gives none to some.
    private func rekeyings(to package: PackageDocument) -> (rekeyings: [String: FontRekeying], lacking: Set<String>) {
        var rekeyings: [String: FontRekeying] = [:]
        var lacking: Set<String> = []
        for (path, key) in fontKeys {
            guard let obfuscation = obfuscatedFonts[path], let new = obfuscation.key(for: package) else {
                lacking.insert(path)
                continue
            }
            rekeyings[path] = obfuscation.rekeying(from: key, to: new)
        }
        return (rekeyings, lacking)
    }

    /// After the fonts were rekeyed for `package`: a font `package` gives no key keeps its own.
    private mutating func updateFontKeys(for package: PackageDocument) {
        for path in fontKeys.keys {
            if let key = obfuscatedFonts[path]?.key(for: package) { fontKeys[path] = key }
        }
    }

    /// The package's missing files and unknown itemrefs, as keys for `openedProblems`.
    private static func packageProblems(_ package: PackageDocument, entries: Set<String>) -> Set<String> {
        Set(package.itemsWithoutEntries(entries).map { "item:\($0.path)" } + package.unknownItemrefs.map { "itemref:\($0.idref)" })
    }

    private func problem(_ kind: SaveProblem.Kind, at element: XML.Element, in package: PackageDocument,
                         _ message: String) -> SaveProblem {
        let position = XML.position(of: element.range.lowerBound, in: package.bytes)
        return SaveProblem(kind: kind, path: packagePath, line: position.line, column: position.column, message: message)
    }

    /// Why package bytes don't read as a package: libxml2's first well-formedness error, or else the package itself.
    private static func problem(reading data: Data, at path: String, _ error: EPUBError) -> SaveProblem {
        if let problem = SaveProblem(notWellFormed: data, at: path, isPackage: true) { return problem }
        let message = switch error {
        case let .invalidPackage(reason): "This isn’t a package document: \(reason)."
        case let .unsupportedVersion(version): "The package declares EPUB version \(version)."
        default: "Tsuzuri can’t read this package document."
        }
        let bytes = [UInt8](data)
        let root = bytes.indices.dropLast().first { bytes[$0] == UInt8(ascii: "<") && !"?!".utf8.contains(bytes[$0 + 1]) }
        let position = XML.position(of: root ?? 0, in: data)
        return SaveProblem(kind: .packageUnreadable, path: path, line: position.line, column: position.column, message: message)
    }

    private static func fileIdentifier(_ url: URL) -> (any NSObjectProtocol)? {
        (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
    }
}

extension ArchiveReader {
    func read(_ path: String) throws(EPUBError) -> Data {
        do { return try data(for: path) } catch { throw .archive(error) }
    }
}
