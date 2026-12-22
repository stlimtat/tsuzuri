import ComicStructure
import EPUBCore
import Foundation
import Persistence

/// A book Work as stored, with its EPUB open. Editing changes `document`; `BookFile.save` writes it.
struct OpenBook: Sendable {
    let work: Work
    var document: EPUBDocument
}

/// Why a book could not be opened, changed or saved, as the screen explains it.
enum BookProblem: LocalizedError, Equatable, Sendable {
    /// Neither this device nor iCloud has the EPUB, or iCloud can't be reached.
    case fileUnavailable
    case damaged
    /// The Work is no longer in the Library, as when another device deleted it.
    case deleted
    /// Another version of the Work, from another device or another window, replaced the one being edited while it had
    /// unsaved edits.
    case changedElsewhere
    case uniqueIdentifierRemoved
    case obfuscatedFontsNeedUUID
    case invalidCover
    /// The EPUB's package document is too broken to edit.
    case notEditable
    /// The changed book could not be written, as when the device is out of space.
    case notSaved
    /// The copy to share could not be written, as when the device is out of space.
    case notShared
    /// The version from another device that a save keeps as a conflict copy is in iCloud but couldn't be downloaded.
    case otherVersionUnavailable
    /// A file in the reading order couldn't be added, renamed, moved or deleted.
    case fileNotChanged(FileRefusal)
    /// The edits would make a book reading systems reject, for these reasons, at least one. Nothing was saved.
    case saveBlocked([SaveProblem])

    /// Why EPUBCore refused a metadata edit.
    init(refusal error: EPUBError) {
        switch error {
        case .uniqueIdentifierRemoved: self = .uniqueIdentifierRemoved
        case .obfuscatedFontsNeedUUID: self = .obfuscatedFontsNeedUUID
        case .invalidCover: self = .invalidCover
        case .archive, .drmProtected, .missingContainer, .missingPackage, .malformedXML, .invalidPackage,
             .unsupportedVersion, .destinationIsSource, .entryNotEditable, .packageMalformed, .saveBlocked, .notInSpine,
             .spinePositionOutOfRange, .invalidFileName, .lastSpineItem, .navigationDocument:
            self = .notEditable
        }
    }

    /// What went wrong, and what the user can do.
    var explanation: String {
        switch self {
        case .fileUnavailable:
            String(localized: "This Work’s EPUB isn’t on this device and couldn’t be downloaded from iCloud. Check your connection, then try again.")
        case .damaged:
            String(localized: "Tsuzuri couldn’t open this Work’s EPUB. The file is damaged.")
        case .deleted:
            String(localized: "This Work is no longer in your Library. It may have been deleted on another device.")
        case .changedElsewhere:
            String(localized: "Your edits are still here. When you save, the version from the other device is kept beside yours as a conflict copy.")
        case .uniqueIdentifierRemoved:
            String(localized: "This EPUB uses this ISBN as its unique identifier. You can change the ISBN, but you can’t remove it.")
        case .obfuscatedFontsNeedUUID:
            String(localized: "This EPUB’s fonts can only be shown with the UUID in this field. Undo this change to save.")
        case .invalidCover:
            String(localized: "This picture can’t be used as a cover. Choose another one.")
        case .notEditable:
            String(localized: "Tsuzuri can’t change this EPUB’s metadata, because the part of the file that holds it is damaged.")
        case .notSaved:
            String(localized: "Tsuzuri couldn’t save this Work. Make sure this device has enough free storage, then try again.")
        case .notShared:
            String(localized: "Tsuzuri couldn’t make a copy of this Work to share. Make sure this device has enough free storage, then try again.")
        case .otherVersionUnavailable:
            String(localized: "The version from your other device couldn’t be downloaded from iCloud, so it can’t be kept as a conflict copy yet. Check your connection, then try again.")
        case .fileNotChanged(let refusal):
            refusal.explanation
        case .saveBlocked(let problems):
            // The first, where an alert is all there is to tell of it; the editor lists them all.
            problems.first.map {
                String(localized: "\($0.path) has a mistake on line \($0.line.asLineNumber): \($0.endedMessage) Fix it, then save.")
            } ?? BookProblem.notEditable.explanation
        }
    }

    var headline: String {
        switch self {
        case .changedElsewhere: String(localized: "This Work Changed on Another Device")
        case .deleted: String(localized: "Not in Your Library")
        case .fileNotChanged: String(localized: "The File Can’t Be Changed")
        case .saveBlocked: String(localized: "This Work Can’t Be Saved Yet")
        default: String(localized: "Something went wrong")
        }
    }

    var errorDescription: String? { explanation }
}

extension Int {
    /// A line's number as the editor's margin shows it, without the grouping text gives numbers: 1200, not 1,200.
    var asLineNumber: String { formatted(.number.grouping(.never)) }
}

extension SaveProblem {
    /// What is wrong, in the user's language; `message`, in English, has the details.
    var summary: String {
        switch kind {
        case .notWellFormed: String(localized: "The markup has a mistake.")
        case .missingFile: String(localized: "The package document lists a file that isn’t in the EPUB.")
        case .unknownSpineItem: String(localized: "The reading order names a file the package document doesn’t list.")
        case .packageUnreadable: String(localized: "Tsuzuri can’t read the package document.")
        case .obfuscatedFontsLostKey: String(localized: "The EPUB’s fonts can’t be shown without the identifier that was changed.")
        }
    }

    /// The message, ending as a sentence does: the parser's messages lack a full stop.
    var endedMessage: String {
        let message = self.message.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.hasSuffix(".") ? message : message + "."
    }
}

/// Why a file in the reading order couldn't be added, renamed, moved or deleted.
enum FileRefusal: Equatable, Sendable {
    case nameEmpty
    case nameTooLong
    case nameEndsWithDot
    case nameHasCharacter(Swift.Character)
    /// Another file in the same folder has the name, letter case aside.
    case nameTaken
    /// The package document doesn't read as one, so nothing that rewrites it can run.
    case packageBroken(line: Int)
    case lastFile
    /// The file holds the table of contents.
    case tableOfContents
    /// What the user can't put right, such as a file the reading order no longer holds.
    case other

    init(_ error: EPUBError) {
        switch error {
        case .invalidFileName(.empty): self = .nameEmpty
        case .invalidFileName(.tooLong): self = .nameTooLong
        case .invalidFileName(.endsWithDot): self = .nameEndsWithDot
        case .invalidFileName(.disallowedCharacter(let character)): self = .nameHasCharacter(character)
        case .invalidFileName(.taken): self = .nameTaken
        case .packageMalformed(let line, _): self = .packageBroken(line: line)
        case .lastSpineItem: self = .lastFile
        case .navigationDocument: self = .tableOfContents
        default: self = .other
        }
    }

    var explanation: String {
        switch self {
        case .nameEmpty: String(localized: "A file needs a name.")
        case .nameTooLong: String(localized: "That name is too long. Choose a shorter one.")
        case .nameEndsWithDot: String(localized: "A file’s name can’t end with a dot.")
        case .nameHasCharacter(let character):
            String(localized: "A file’s name can’t contain “\(character.description)”.")
        case .nameTaken: String(localized: "Another file in this folder has that name. Choose another one.")
        case .packageBroken(let line):
            String(localized: "The package document has a mistake on line \(line.asLineNumber). Fix it before you add, rename, move or delete files.")
        case .lastFile: String(localized: "The reading order needs at least one file, so its last file can’t be deleted.")
        case .tableOfContents: String(localized: "This file holds the table of contents, so it can’t be deleted.")
        case .other: String(localized: "Tsuzuri couldn’t change this file.")
        }
    }
}

/// Opens a book Work's EPUB from the Library and writes it back: files in the Library are immutable, so a save stores
/// new ones, points the Work at them and then removes those they replace.
enum BookFile {
    /// The book Work with this ID as `store` holds it now, with its EPUB open, downloaded if needed.
    static func open(_ id: Work.ID, in store: any LibraryStore) async throws -> OpenBook {
        let (work, file) = try await savedEPUB(id, in: store)
        do { return OpenBook(work: work, document: try EPUBDocument(contentsOf: file)) } catch { throw BookProblem.damaged }
    }

    /// The book Work with this ID as `store` holds it now, and a copy of its saved EPUB for an editing session to read
    /// from, alone in a new directory under the temporary directory: a save, or a version from another device, removes
    /// the Library's file while undo still needs what it holds.
    static func editingCopy(_ id: Work.ID, in store: any LibraryStore) async throws -> (Work, URL) {
        let (work, file) = try await savedEPUB(id, in: store)
        let directory = URL.temporaryDirectory.appending(path: "Editing-\(UUID().uuidString)", directoryHint: .isDirectory)
        let copy = directory.appending(path: "copy.epub")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: copy)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            // Gone since it was found: another version replaced it, which a sync brings in.
            if !FileManager.default.fileExists(atPath: file.path) { throw PersistenceError.notFound(file.lastPathComponent) }
            throw BookProblem.fileUnavailable
        }
        return (work, copy)
    }

    /// What the Library calls the version of a book kept beside the one that won, until it is next saved (ADR 0010).
    nonisolated static func conflictCopyName(_ name: String) -> String {
        String(localized: "\(name) (conflict copy)",
               comment: "A Work saved on two devices at once: the name of the version kept beside the newer one.")
    }

    /// The book Work with this ID as `store` holds it now, and its saved EPUB, downloaded if needed.
    static func savedEPUB(_ id: Work.ID, in store: any LibraryStore) async throws -> (Work, URL) {
        guard let work = try await store.works(kind: nil).first(where: { $0.id == id }) else { throw BookProblem.deleted }
        guard let source = work.sources.first else { throw BookProblem.fileUnavailable }
        return (work, try await store.fileURL(for: source.fileRef))
    }

    /// Saves the book's document and what the Work record takes from it: its name, source language, authors, series and
    /// cover. Refuses to overwrite a version of the Work that `book` was not opened from, unless it is `newer`, the one
    /// the user was told of: that one is kept as a conflict copy with files of its own (ADR 0010). Returns the book as
    /// saved.
    static func save(_ book: OpenBook, replacing newer: Work? = nil, in store: any LibraryStore,
                     at now: Date) async throws(BookProblem) -> OpenBook {
        let works: [Work]
        do { works = try await store.works(kind: nil) } catch { throw .notSaved }
        guard let current = works.first(where: { $0.id == book.work.id }) else { throw .deleted }
        guard current == book.work || current == newer else { throw .changedElsewhere }
        let replaced = current == book.work ? nil : current

        let directory = URL.temporaryDirectory.appending(path: "Save-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        var added: Set<FileRef> = []
        let saved: OpenBook
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appending(path: "saved.epub")
            try book.document.save(to: file)
            let epub = try await store.store(file: file, kind: .source)
            added.insert(epub)
            let document = try EPUBDocument(contentsOf: try await store.fileURL(for: epub))
            let cover = try await BookImporter.storeCover(of: document, in: store)
            if let cover { added.insert(cover) }

            if let replaced { added.formUnion(try await keepCopy(of: replaced, in: store, at: now)) }
            var work = book.work
            // Later than the version it replaces even if this device's clock is behind: last-writer-wins must not bring
            // back a record whose files this save removes. By 2 ms, as a conflict copy can be stamped 1 ms early (ADR 0010).
            work.updatedAt = max(now, current.updatedAt.addingTimeInterval(0.002))
            work.title = BookImporter.name(of: document.metadata, inFileNamed: work.sources[0].fileName)
            work.sourceLanguage = BookImporter.sourceLanguage(from: document.metadata.languages)
            work.book = BookSummary(document.metadata, cover: cover)
            work.sources[0].derivedFrom = work.sources[0].fileRef
            work.sources[0].fileRef = epub
            work.sources[0].byteSize = try BookImporter.size(of: file)
            work.sources[0].updatedAt = work.updatedAt
            try await store.save(work)
            saved = OpenBook(work: work, document: document)
        } catch {
            await removeUnnamed(added, in: store)
            if case EPUBError.saveBlocked(let problems) = error { throw .saveBlocked(problems) }
            throw error as? BookProblem ?? .notSaved
        }

        // The store drops a save of a Work deleted elsewhere without an error, so only a read shows whether it was kept.
        if let works = try? await store.works(kind: nil), !works.contains(where: { $0.id == book.work.id }) {
            await removeUnnamed(added, in: store)
            throw .deleted
        }
        await removeUnnamed(book.work.bookFiles.union(replaced?.bookFiles ?? []), in: store)
        return saved
    }

    /// Stores `version` as its conflict copy, with copies of its files, unless the Library has that copy already, as when
    /// a sync kept it. Returns the files it stored. When a file of the version hasn't reached iCloud, the copy shares
    /// them all, as a sync's does; one that can't be downloaded for another reason makes the save wait (ADR 0010). A
    /// save that fails after this leaves the copy, which a retry reuses.
    private static func keepCopy(of version: Work, in store: any LibraryStore, at now: Date) async throws -> Set<FileRef> {
        guard let id = version.conflictCopyID, try await !store.works(kind: nil).contains(where: { $0.id == id }) else {
            return []
        }
        let name = conflictCopyName(version.title)
        var files: [FileRef: FileRef] = [:]
        do {
            for ref in version.bookFiles.sorted(by: { $0.id < $1.id }) {
                let kind: FileKind = version.book?.cover == ref ? .cover : .source
                let file: URL
                do { file = try await store.fileURL(for: ref) } catch PersistenceError.notFound {
                    for ref in files.values { try? await store.removeFile(ref) }
                    try await store.save(version.conflictCopy(id: id, title: name, at: now, files: [:]))
                    return []
                } catch {
                    throw BookProblem.otherVersionUnavailable
                }
                files[ref] = try await store.store(file: file, kind: kind)
            }
            try await store.save(version.conflictCopy(id: id, title: name, at: now, files: files))
        } catch {
            for ref in files.values { try? await store.removeFile(ref) }
            throw error
        }
        return Set(files.values)
    }

    /// Removes the files that no stored Work names: a conflict copy can hold those of a version this save replaced (ADR
    /// 0010). When the Library can't be read it removes none: a file left behind is better than a Work without its EPUB.
    private static func removeUnnamed(_ files: Set<FileRef>, in store: any LibraryStore) async {
        guard let works = try? await store.works(kind: nil) else { return }
        for ref in files.subtracting(works.flatMap(\.bookFiles)) { try? await store.removeFile(ref) }
    }
}

extension Work {
    /// The files a book Work names.
    fileprivate var bookFiles: Set<FileRef> { Set(sources.map(\.fileRef) + [book?.cover].compactMap { $0 }) }
}

extension BookSummary {
    /// What the Library shows of a book, from its EPUB's metadata and the stored thumbnail of its cover.
    init(_ metadata: BookMetadata, cover: FileRef?) {
        self.init(authors: metadata.authors.map(\.name),
                  series: metadata.series.map { BookSeries(name: $0.name, number: $0.number) }, cover: cover)
    }
}
