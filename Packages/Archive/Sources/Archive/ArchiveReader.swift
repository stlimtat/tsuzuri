internal import CArchive
import Foundation

/// Opening reads every entry once, so a damaged archive, an unsafe path or a zip bomb fails at open rather than
/// halfway through a later read. Reads check the limits again in case the file has changed since.
public struct ArchiveReader: Sendable {
    /// In archive order, without directories.
    public let entries: [ArchiveEntry]
    private let url: URL
    private let limits: ArchiveLimits

    public init(contentsOf url: URL, limits: ArchiveLimits = ArchiveLimits()) throws(ArchiveError) {
        let handle = try ReadHandle(url: url, limits: limits)
        var entries: [ArchiveEntry] = []
        var paths = Set<String>()
        var total: Int64 = 0
        while let file = try handle.nextFile() {
            guard paths.insert(file.path).inserted else { throw .duplicatePath(file.path) }
            let read = try handle.readData(of: file, budget: limits.maxTotalUncompressedSize - total) { _ in }
            total += read.uncompressedSize
            entries.append(ArchiveEntry(
                path: file.path, method: file.method,
                compressedSize: read.compressedSize, uncompressedSize: read.uncompressedSize))
        }
        self.entries = entries
        self.url = url
        self.limits = limits
    }

    public func data(for path: String) throws(ArchiveError) -> Data {
        guard entries.contains(where: { $0.path == path }) else { throw .entryNotFound(path) }
        let handle = try ReadHandle(url: url, limits: limits)
        while let file = try handle.nextFile() {
            if file.path == path {
                var bytes = Data()
                _ = try handle.readData(of: file, budget: limits.maxTotalUncompressedSize) { bytes.append(contentsOf: $0) }
                return bytes
            }
        }
        throw .entryNotFound(path)
    }

    /// Every entry with its bytes and compression method, in archive order, read in one pass: what
    /// `ArchiveWriter.write(_:to:)` takes to write the archive again. Reading each entry with `data(for:)` instead
    /// re-opens the archive and walks the entries before it every time.
    public func items() throws(ArchiveError) -> [ArchiveItem] {
        let handle = try ReadHandle(url: url, limits: limits)
        var items: [ArchiveItem] = []
        var total: Int64 = 0
        while let file = try handle.nextFile() {
            var bytes = Data()
            let read = try handle.readData(of: file, budget: limits.maxTotalUncompressedSize - total) { bytes.append(contentsOf: $0) }
            total += read.uncompressedSize
            items.append(ArchiveItem(path: file.path, contents: bytes, method: file.method))
        }
        guard items.map(\.path) == entries.map(\.path) else { throw .changedSinceOpened }
        return items
    }

    /// Writes `items` as a new ZIP archive at `url`, as `ArchiveWriter.write(_:to:)` does, copying the entries they name
    /// from this archive a piece at a time, so memory use doesn't grow with the archive. This archive is read in one pass
    /// while the items name its entries in archive order; each step back to an earlier entry starts another. Fails if the
    /// archive no longer has the entries it was opened with, or if `url` is this archive. On failure no file is left at
    /// `url`, but for this archive itself.
    public func write(_ items: [ArchiveCopyItem], to url: URL) throws(ArchiveError) {
        if let destination = Self.fileIdentifier(url), destination.isEqual(Self.fileIdentifier(self.url)) {
            throw .writeFailed("the destination is the archive being read")
        }
        let paths = Set(entries.map(\.path))
        for case .entry(let path, _) in items.map(\.contents) where !paths.contains(path) { throw .entryNotFound(path) }
        try ArchiveWriter.write(items, copying: try EntryCursor(url: self.url, limits: limits, entries: entries), to: url)
    }

    private static func fileIdentifier(_ url: URL) -> (any NSObjectProtocol)? {
        (try? URL(filePath: url.path).resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
    }
}

extension ArchiveError {
    fileprivate static let changedSinceOpened = corrupt("the archive changed after it was opened")
}

/// Reads an opened archive's entries again, checking on the way that they are still those it was opened with.
final class EntryCursor {
    private let url: URL
    private let limits: ArchiveLimits
    private let entries: [ArchiveEntry]
    private let indices: [String: Int]
    private var handle: ReadHandle
    /// The index in `entries` of the entry `handle` gives next.
    private var next = 0

    init(url: URL, limits: ArchiveLimits, entries: [ArchiveEntry]) throws(ArchiveError) {
        self.url = url
        self.limits = limits
        self.entries = entries
        indices = Dictionary(entries.enumerated().map { ($1.path, $0) }) { first, _ in first }
        handle = try ReadHandle(url: url, limits: limits)
    }

    /// The bytes the entry at `path` had when the archive was opened, which `read(_:_:)` gives exactly or fails.
    func size(of path: String) throws(ArchiveError) -> Int64 {
        guard let index = indices[path] else { throw .entryNotFound(path) }
        return entries[index].uncompressedSize
    }

    /// Passes the entry's bytes to `body` a piece at a time, with each piece's offset.
    func read(_ path: String, _ body: (UnsafeMutableRawBufferPointer, Int) throws(ArchiveError) -> Void) throws(ArchiveError) {
        guard let index = indices[path] else { throw .entryNotFound(path) }
        if index < next {
            handle = try ReadHandle(url: url, limits: limits)
            next = 0
        }
        var file: ReadHandle.File?
        while next <= index { file = try advance() }
        guard let file else { throw .changedSinceOpened }
        let size = entries[index].uncompressedSize
        var offset = 0
        _ = try handle.readData(of: file, budget: limits.maxTotalUncompressedSize) { piece throws(ArchiveError) in
            guard Int64(offset + piece.count) <= size else { throw .changedSinceOpened }
            // `body` may change the piece, not its length.
            try body(piece, offset)
            offset += piece.count
        }
        guard Int64(offset) == size else { throw .changedSinceOpened }
    }

    /// Checks the entries after the last one read, so that a change anywhere in the archive's listing is found.
    func finish() throws(ArchiveError) {
        while try advance() != nil {}
    }

    /// The next file, or nil at the end of the archive.
    private func advance() throws(ArchiveError) -> ReadHandle.File? {
        let file = try handle.nextFile()
        guard file?.path == (next < entries.count ? entries[next].path : nil) else { throw .changedSinceOpened }
        if file != nil { next += 1 }
        return file
    }
}

/// An open libarchive reader that walks a ZIP's entries in archive order, enforcing the limits as it goes.
final class ReadHandle {
    struct File {
        let path: String
        let method: CompressionMethod
    }

    /// An entry's compression ratio is checked only past this many output bytes (see `ArchiveLimits`).
    static let ratioGrace: Int64 = 1 << 20

    private let archive: OpaquePointer
    private let limits: ArchiveLimits
    private var headerCount = 0

    init(url: URL, limits: ArchiveLimits) throws(ArchiveError) {
        guard let archive = archive_read_new() else { throw .corrupt("libarchive could not allocate a reader") }
        self.archive = archive
        self.limits = limits
        // Only the seekable reader: it trusts the central directory, as other ZIP tools do, rather than local
        // headers that a crafted archive can make disagree with it.
        archive_read_support_format_zip_seekable(archive)
        let status = url.withUnsafeFileSystemRepresentation { archive_read_open_filename(archive, $0, 64 * 1024) }
        guard status == ARCHIVE_OK else { throw .corrupt(errorMessage) }
    }

    deinit { archive_read_free(archive) }

    /// The next regular file, skipping directories, or nil at the end of the archive.
    func nextFile() throws(ArchiveError) -> File? {
        while true {
            var entry: OpaquePointer?
            let status = archive_read_next_header(archive, &entry)
            if status == ARCHIVE_EOF { return nil }
            // A warning here means the local header disagrees with the central directory: treat it as damage.
            guard status == ARCHIVE_OK, let entry else { throw .corrupt(errorMessage) }
            headerCount += 1
            guard headerCount <= limits.maxEntryCount else { throw .tooManyEntries(limit: limits.maxEntryCount) }

            let type = archive_entry_filetype(entry) & 0o170000
            if type == 0o040000 { continue }
            let name = archive_entry_pathname(entry).map { String(validatingCString: $0) } ?? nil
            guard let name, let path = archivePath(name) else {
                throw .unsafePath(archive_entry_pathname(entry).map { String(cString: $0) } ?? "")
            }
            guard type == 0o100000, archive_entry_is_encrypted(entry) == 0, let method else {
                throw .unsupportedEntry(path)
            }
            return File(path: path, method: method)
        }
    }

    /// Reads the current entry's data, passing it to `body` a piece at a time and failing once it expands past `budget`
    /// bytes or past the compression-ratio limit. Sizes are counted from the bytes actually produced and consumed.
    func readData(of file: File, budget: Int64, _ body: (UnsafeMutableRawBufferPointer) throws(ArchiveError) -> Void)
        throws(ArchiveError) -> (compressedSize: Int64, uncompressedSize: Int64) {
        let start = archive_filter_bytes(archive, 0)
        var produced: Int64 = 0
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let count = archive_read_data(archive, buffer.baseAddress, buffer.count)
            if count == 0 { break }
            guard count > 0 else { throw .corrupt(errorMessage) }
            produced += Int64(count)
            guard produced <= budget else { throw .totalSizeExceeded(limit: limits.maxTotalUncompressedSize) }
            let consumed = archive_filter_bytes(archive, 0) - start
            let (allowed, overflow) = consumed.multipliedReportingOverflow(by: limits.maxCompressionRatio)
            if produced > Self.ratioGrace, !overflow, produced > allowed {
                throw .compressionRatioExceeded(path: file.path, limit: limits.maxCompressionRatio)
            }
            try body(UnsafeMutableRawBufferPointer(rebasing: buffer[..<count]))
        }
        return (archive_filter_bytes(archive, 0) - start, produced)
    }

    /// libarchive reports a ZIP entry's compression only in the format name, such as "ZIP 2.0 (deflation)".
    private var method: CompressionMethod? {
        let format = String(cString: archive_format_name(archive))
        if format.hasSuffix("(uncompressed)") { return .stored }
        if format.hasSuffix("(deflation)") { return .deflated }
        return nil
    }

    private var errorMessage: String {
        archive_error_string(archive).map { String(cString: $0) } ?? "unknown libarchive error"
    }
}
