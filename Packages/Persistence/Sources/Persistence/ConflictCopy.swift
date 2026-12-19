import ComicStructure
import Foundation

/// Which saves of a book are concurrent, and the Work that keeps the one losing last-writer-wins (ADR 0010).
extension Work {
    /// Whether this version, still waiting to upload, and `other` were saved without either knowing of the other: neither
    /// was built from the other. `history` is every file this version is known to be built from, directly or not.
    /// False for comics, and when either version doesn't say what it was built from.
    func isConcurrent(with other: Work, history: Set<FileRef>) -> Bool {
        guard kind == .book, other.kind == .book, let mine = sources.first, let theirs = other.sources.first,
              let myBase = mine.derivedFrom, let theirBase = theirs.derivedFrom else { return false }
        return mine.fileRef != theirs.fileRef && theirBase != mine.fileRef
            && myBase != theirs.fileRef && !history.contains(theirs.fileRef)
    }

    /// Whether the files of a version that lost can leave iCloud once no Work here names them. Every save of a book writes
    /// files of its own, so no other version can need them. A comic's saves keep most of its files, so another device may
    /// have built a later one, still unknown here, from the version that lost.
    var hasFilesOfItsOwn: Bool { kind == .book }

    /// The ID of the conflict copy that keeps this version: its EPUB file's UUID, so however often or wherever the same
    /// conflict is noticed, the copy is the same Work. Nil without an EPUB.
    public var conflictCopyID: Work.ID? { sources.first?.fileRef.uuid }

    /// This version as a Work of its own, naming `files`' values in place of the files that are its keys.
    /// `updatedAt` is the version's, so any later save of the copy wins over the copy being made again. It is a moment
    /// earlier when the copy still shares a file, so the same copy made elsewhere with files of its own wins over it.
    public func conflictCopy(id: Work.ID, title: String, at now: Date, files: [FileRef: FileRef]) -> Work {
        var copy = self
        copy.id = id
        copy.createdAt = now
        copy.title = title
        for index in copy.sources.indices {
            copy.sources[index].fileRef = files[copy.sources[index].fileRef] ?? copy.sources[index].fileRef
            // The start of a history of its own: nothing is concurrent with the copy itself.
            copy.sources[index].derivedFrom = nil
        }
        if let cover = book?.cover { copy.book?.cover = files[cover] ?? cover }
        if !copy.fileRefs.isDisjoint(with: fileRefs) { copy.updatedAt -= 0.001 }
        return copy
    }
}
