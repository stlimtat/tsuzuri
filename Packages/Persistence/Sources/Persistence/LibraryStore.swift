import ComicStructure
import Foundation

public enum FileKind: String, Sendable, CaseIterable {
    case source, pageImage, referenceCrop, renderVideo
    /// A book's cover thumbnail for the Library, extracted from its EPUB (which is a `source`).
    case cover
}

public enum SyncStatus: Equatable, Sendable {
    case synced, syncing, offline, iCloudFull
    case error(String)
}

public enum PersistenceError: Error, Equatable, Sendable {
    case notFound(String)
    /// A FileRef that is not `<kind>/<uuid>[.<ext>]`, e.g. a path-traversal attempt from a tampered record.
    case invalidFileRef(String)
    /// The file has no copy in iCloud, so evicting the local copy would lose it.
    case notSafelyInCloud(FileRef)
    /// A stored record could not be decoded; it is left on disk untouched.
    case corruptRecord(String, underlying: String)
}

public protocol LibraryStore: Sendable {
    func works(kind: WorkKind?) async throws -> [Work]
    func save(_ work: Work) async throws
    /// Deletes the Work's record and every file it references that no other Work does.
    func delete(_ workID: Work.ID) async throws
    /// Downloads the file first if only iCloud has it. Throws `PersistenceError.notFound(ref.id)` if neither has
    /// it, as when another device replaced the file and removed it: sync, then open the file the Work now names.
    func fileURL(for ref: FileRef) async throws -> URL
    /// Whether the file is on this device, so it opens without downloading.
    func isDownloaded(_ ref: FileRef) async throws -> Bool
    func store(file: URL, kind: FileKind) async throws -> FileRef
    func evictLocalCopy(_ ref: FileRef) async throws
    /// Deletes a file no saved Work references any more, such as the EPUB a book save replaced, from this device
    /// and from iCloud. Removing a file that is already gone is not an error.
    func removeFile(_ ref: FileRef) async throws
    var syncStatus: AsyncStream<SyncStatus> { get }
}

/// The Library on this device: one versioned JSON record per Work in `works/`, files in `files/<kind>/`.
// Local only, so it reports `.offline` and refuses eviction; `CloudLibraryStore` is the synced Library.
public actor LocalLibraryStore: LibraryStore {
    let layout: LibraryLayout

    public init(root: URL) throws {
        layout = LibraryLayout(root: root)
        try layout.createDirectories()
    }

    /// Every Work whose record decodes. A damaged record costs only its own Work, and stays on disk; one that can't be
    /// read at all, as while the device is locked, throws: the Work isn't gone, so the Library mustn't list without it.
    public func works(kind: WorkKind?) async throws -> [Work] {
        try contents().works.filter { kind == nil || $0.kind == kind }.sorted { $0.createdAt < $1.createdAt }
    }

    /// What `works/` holds for a Work.
    enum StoredRecord {
        case missing, intact(Work)
        /// Read, but not a Work this build can decode.
        case damaged(any Error)
    }

    private func read(_ url: URL) throws -> StoredRecord {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw Self.corrupt(url, error) }
        do { return .intact(try ComicSchema.decode(data)) } catch { return .damaged(error) }
    }

    private static func corrupt(_ url: URL, _ error: any Error) -> PersistenceError {
        .corruptRecord(url.lastPathComponent, underlying: String(describing: error))
    }

    func record(_ id: Work.ID) throws -> StoredRecord { try read(layout.recordURL(id)) }

    /// The Works that decode, and why each damaged record doesn't, by file name.
    private func contents() throws -> (works: [Work], damaged: [String: PersistenceError]) {
        var works: [Work] = [], damaged: [String: PersistenceError] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: layout.worksDir, includingPropertiesForKeys: nil)
        where url.pathExtension == "json" {
            switch try read(url) {
            case .missing: break
            case .intact(let work): works.append(work)
            case .damaged(let error): damaged[url.lastPathComponent] = Self.corrupt(url, error)
            }
        }
        return (works, damaged)
    }

    /// The file names of the damaged records.
    func damagedRecords() throws -> Set<String> { Set(try contents().damaged.keys) }

    /// Every Work, or throws if any record is damaged: what that one names is unknown.
    private func allWorks() throws -> [Work] {
        let (works, damaged) = try contents()
        if let error = damaged.values.first { throw error }
        return works
    }

    /// Copies a damaged record to `<id>.<uuid>.damaged` beside it, so what it held stays on disk once it is replaced. A
    /// copy, not a move: if the app stops before the replacement is written, the record is still known to be damaged.
    private func setAside(_ id: Work.ID) throws {
        let url = layout.recordURL(id)
        try FileManager.default.copyItem(at: url, to: url.deletingPathExtension().appendingPathExtension("\(UUID().uuidString).damaged"))
    }

    /// Writes the Work's record; one there that is damaged is set aside first.
    func replaceRecord(_ id: Work.ID, with payload: Data) throws {
        if case .damaged = try record(id) { try setAside(id) }
        try payload.write(to: layout.recordURL(id), options: [.atomic, .completeFileProtection])
    }

    /// Takes a damaged record out of the Library, keeping what it held.
    func retireDamagedRecord(_ id: Work.ID) throws {
        try setAside(id)
        try FileManager.default.removeItem(at: layout.recordURL(id))
    }

    /// Those of `refs` that no Work names. None when any record can't be read or is damaged: a file left behind is better
    /// than a Work without its files.
    func unnamed(_ refs: Set<FileRef>) -> Set<FileRef> {
        guard let works = try? allWorks() else { return [] }
        return works.reduce(refs) { $0.subtracting($1.fileRefs) }
    }

    /// Whether a Work names each of `refs`, or nil when that is unknown because a record can't be read or is damaged.
    func areNamed(_ refs: Set<FileRef>) -> [FileRef: Bool]? {
        guard let works = try? allWorks() else { return nil }
        let named = works.reduce(into: Set<FileRef>()) { $0.formUnion($1.fileRefs) }
        return Dictionary(uniqueKeysWithValues: refs.map { ($0, named.contains($0)) })
    }

    /// Rejects a Work that breaks an invariant, so one bad save can't make the Library unreadable.
    public func save(_ work: Work) async throws { try write(work) }

    /// Saves the Work unless the Library already has one with its ID.
    func saveIfNew(_ work: Work) throws {
        if try self.work(work.id) == nil { try write(work) }
    }

    private func write(_ work: Work) throws {
        try Invariants.validate(work)
        try replaceRecord(work.id, with: ComicSchema.encode(work))
    }

    /// The Work with this ID, or nil if the Library has none. Throws if its record is damaged.
    func work(_ id: Work.ID) throws -> Work? {
        switch try record(id) {
        case .missing: nil
        case .intact(let work): work
        case .damaged(let error): throw Self.corrupt(layout.recordURL(id), error)
        }
    }

    public func delete(_ workID: Work.ID) async throws { _ = try remove(workID) }

    /// Deletes the Work and the files only it names, returning both.
    @discardableResult
    func remove(_ workID: Work.ID) throws -> (work: Work, files: Set<FileRef>) {
        guard let work = try work(workID) else { throw PersistenceError.notFound(workID.uuidString) }
        // Record first: a failure part-way leaves orphaned files, never a Work pointing at missing files.
        try FileManager.default.removeItem(at: layout.recordURL(work.id))
        return (work, try deleteUnnamed(work.fileRefs))
    }

    /// Deletes this device's copies of those of `refs` that no Work names, returning those.
    @discardableResult
    func deleteUnnamed(_ refs: Set<FileRef>) throws -> Set<FileRef> {
        let unnamed = unnamed(refs)
        for ref in unnamed { try deleteLocalCopy(ref) }
        return unnamed
    }

    func deleteLocalCopy(_ ref: FileRef) throws {
        let file = try layout.fileURL(ref)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    public func fileURL(for ref: FileRef) async throws -> URL {
        let url = try layout.fileURL(ref)
        guard FileManager.default.fileExists(atPath: url.path) else { throw PersistenceError.notFound(ref.id) }
        return url
    }

    public func isDownloaded(_ ref: FileRef) async throws -> Bool {
        FileManager.default.fileExists(atPath: try layout.fileURL(ref).path)
    }

    public func store(file: URL, kind: FileKind) async throws -> FileRef {
        let ext = file.pathExtension.lowercased()
        let ref = FileRef("\(kind.rawValue)/\(UUID().uuidString)" + (ext.isEmpty ? "" : ".\(ext)"))
        try FileManager.default.copyItem(at: file, to: try layout.fileURL(ref))
        return ref
    }

    public func evictLocalCopy(_ ref: FileRef) async throws {
        _ = try await fileURL(for: ref)
        throw PersistenceError.notSafelyInCloud(ref)
    }

    /// Leaves the file while any record can't be read or is damaged: that Work may name it, and `works` doesn't list it
    /// for the caller to check.
    public func removeFile(_ ref: FileRef) async throws {
        try ref.validate()
        if areNamed([ref]) != nil { try deleteLocalCopy(ref) }
    }

    public nonisolated var syncStatus: AsyncStream<SyncStatus> {
        AsyncStream { $0.yield(.offline); $0.finish() }
    }
}
