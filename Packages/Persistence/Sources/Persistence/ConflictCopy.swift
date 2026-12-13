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

    /// This version as a Work of its own, naming the same files. Its ID is its EPUB file's UUID, so however often or
    /// wherever the same conflict is noticed, the copy is the same Work. Nil without an EPUB.
    /// `updatedAt` stays, so any later save of the copy wins over the copy being made again.
    func conflictCopy(named name: (String) -> String, at now: Date) -> Work? {
        guard let id = sources.first?.fileRef.uuid else { return nil }
        var copy = self
        copy.id = id
        copy.createdAt = now
        copy.title = name(title)
        return copy
    }
}
