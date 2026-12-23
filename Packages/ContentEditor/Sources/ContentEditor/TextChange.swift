import Foundation

/// One place where a text differs from another: `range` of the old text becomes `text`.
struct TextChange: Equatable {
    var range: NSRange
    var text: String

    /// What turns `old` into `new`, from the start on, as finely as lines, then what quotes set apart in a line, pair up:
    /// a rename rewrites links and leaves the text between them, which a selection there stays on.
    static func fine(from old: String, to new: String, cursor: Int, separators: [String] = ["\n", "\"", "'"]) -> [TextChange] {
        guard old.utf16.count != new.utf16.count || !old.utf16.elementsEqual(new.utf16) else { return [] }
        guard let separator = separators.first else { return whole(from: old, to: new, cursor: cursor).map { [$0] } ?? [] }
        let (pieces, newPieces) = (old.components(separatedBy: separator), new.components(separatedBy: separator))
        guard pieces.count == newPieces.count else { return whole(from: old, to: new, cursor: cursor).map { [$0] } ?? [] }
        var (changes, start) = ([TextChange](), 0)
        for (piece, newPiece) in zip(pieces, newPieces) {
            for var change in fine(from: piece, to: newPiece, cursor: cursor - start, separators: Array(separators.dropFirst())) {
                change.range.location += start
                changes.append(change)
            }
            start += piece.utf16.count + 1
        }
        return changes
    }

    /// The one change that turns `old` into `new`; nil when they are the same.
    static func whole(from old: String, to new: String, cursor: Int) -> TextChange? {
        let (old, new) = (old as NSString, new as NSString)
        var (start, oldEnd, newEnd) = (0, old.length, new.length)
        while start < min(oldEnd, newEnd), old.character(at: start) == new.character(at: start) { start += 1 }
        while oldEnd > start, newEnd > start, old.character(at: oldEnd - 1) == new.character(at: newEnd - 1) {
            (oldEnd, newEnd) = (oldEnd - 1, newEnd - 1)
        }
        guard start < oldEnd || start < newEnd else { return nil }
        // Text added or taken beside more that starts the same could be either's: it is the cursor's.
        var (atCursor, isAlike) = (0, true)
        while isAlike, oldEnd - atCursor > cursor {
            let before = start - atCursor - 1
            isAlike = before >= 0 && (start == oldEnd && old.character(at: before) == new.character(at: newEnd - atCursor - 1)
                || start == newEnd && old.character(at: before) == old.character(at: oldEnd - atCursor - 1))
            if isAlike { atCursor += 1 }
        }
        if isAlike { (start, oldEnd, newEnd) = (start - atCursor, oldEnd - atCursor, newEnd - atCursor) }
        // Whole characters: half of an emoji's surrogate pair, or of a CR LF, isn't text of its own.
        let taken = old.length - new.length
        func character(at place: Int) -> NSRange? {
            guard place > 0, place < old.length else { return nil }
            let character = old.rangeOfComposedCharacterSequence(at: place)
            return character.location < place ? character : nil
        }
        start = character(at: start)?.location ?? start
        oldEnd = character(at: oldEnd)?.upperBound ?? oldEnd
        newEnd = max(oldEnd - taken, start)
        return TextChange(range: NSRange(location: start, length: oldEnd - start),
                          text: new.substring(with: NSRange(location: start, length: newEnd - start)))
    }

    /// Where `selection` of the old text is once this change is made: on its text, or where the change starts when that
    /// is replaced.
    func moving(_ selection: NSRange) -> NSRange {
        if selection.location >= range.upperBound {
            NSRange(location: selection.location + text.utf16.count - range.length, length: selection.length)
        } else if selection.upperBound > range.location {
            NSRange(location: min(selection.location, range.location), length: 0)
        } else {
            selection
        }
    }
}
