@testable import ContentEditor
import Foundation
import Testing

@Suite struct TextChangeTests {
    private func applying(_ changes: [TextChange], to text: String) -> String {
        changes.reversed().reduce(text) { ($0 as NSString).replacingCharacters(in: $1.range, with: $1.text) }
    }

    /// Review #68: a rename's links are each a change of their own, so what is between them, the cursor too, stays.
    @Test func linksRewrittenOnTwoLinesAreTwoChanges() {
        let old = "<a href=\"b.xhtml\"/>\n<p>猫</p>\n<a href=\"b.xhtml\"/>"
        let new = old.replacing("b.xhtml", with: "notes.xhtml")
        let cursor = (old as NSString).range(of: "猫")
        let changes = TextChange.fine(from: old, to: new, cursor: cursor.location)
        #expect(changes.count == 2 && applying(changes, to: old) == new)
        let moved = changes.reversed().reduce(cursor) { $1.moving($0) }
        #expect((new as NSString).substring(with: moved) == "猫")
    }

    /// Review #68: links on one line too.
    @Test(arguments: ["\"", "'"]) func linksRewrittenOnOneLineLeaveTheTextBetweenThem(quote: String) {
        let old = "<p id=\"p\">Don't<a href=\"b.xhtml\">1</a> 猫 <a href=\"b.xhtml\">2</a></p>".replacing("\"b.xhtml\"", with: quote + "b.xhtml" + quote)
        let new = old.replacing("b.xhtml", with: "notes.xhtml")
        let cursor = (old as NSString).range(of: "猫")
        let changes = TextChange.fine(from: old, to: new, cursor: cursor.location)
        #expect(changes.count == 2 && applying(changes, to: old) == new)
        #expect((new as NSString).substring(with: changes.reversed().reduce(cursor) { $1.moving($0) }) == "猫")
    }

    /// The same numbers each run, so a failure comes back.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64 = 68
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Any text turns into any other, to the code unit, without splitting a character of the old one.
    @Test func theChangesGiveTheNewText() {
        let pieces = ["a", "b", "\"", "'", "\n", "\r\n", "\r", "😀", "😁", "👩‍👩‍👧", "e\u{301}", "\u{301}", "é", "🇯🇵", "🇸🇬", ""]
        var random = Seeded()
        func text() -> String { (0..<Int.random(in: 0...8, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined() }
        for _ in 0..<20_000 {
            let (old, new) = (text(), text())
            let cursor = Int.random(in: 0...old.utf16.count, using: &random)
            for changes in [TextChange.fine(from: old, to: new, cursor: cursor),
                            TextChange.whole(from: old, to: new, cursor: cursor).map { [$0] } ?? []] {
                let result = applying(changes, to: old)
                #expect(Array(result.utf16) == Array(new.utf16), "\(old.debugDescription) to \(new.debugDescription), cursor \(cursor): \(changes)")
                guard Array(result.utf16) == Array(new.utf16) else { return }
            }
        }
    }
}
