#if canImport(Runestone)
@testable import ContentEditor
import Runestone
import SwiftUI
import Testing
import UIKit

/// #67, QA: the undo UIKit uses in the editor, its text's own, holds the session's steps and none of Runestone's.
@MainActor @Suite struct CodeEditorTests {
    @Test func theTextsUndoRunsTheSessionsAndKeepsNoTypingOfItsOwn() async throws {
        let view = CodeEditor.EditorView()
        var undone = 0, redone = 0
        (view.undo, view.redo) = ({ undone += 1 }, { redone += 1 })
        view.text = "<p>a</p>"
        view.selectedRange = NSRange(location: 3, length: 0)
        view.insertText("b")
        #expect(view.text == "<p>ba</p>")
        view.mirror(canUndo: false, canRedo: false, force: true)
        let manager = try #require(view.undoManager)
        #expect(!manager.canUndo && !manager.canRedo, "Runestone's step for the typing is gone")
        #expect(manager.isUndoRegistrationEnabled, "typing from the keyboard needs it")

        view.mirror(canUndo: true, canRedo: true)
        #expect(manager.canUndo && manager.canRedo)
        manager.undo()
        try await Task.sleep(for: .milliseconds(50))
        #expect(undone == 1 && redone == 0 && view.text == "<p>ba</p>", "the session's undo ran, not the text's")

        view.mirror(canUndo: false, canRedo: true)
        #expect(!manager.canUndo && manager.canRedo)
        manager.redo()
        try await Task.sleep(for: .milliseconds(50))
        #expect(undone == 1 && redone == 1)
    }

    /// Review: text set from elsewhere, as the toolbar's Undo sets it, clears the text's undo, and the steps come back
    /// though the session's are as they were.
    @Test func theStepsComeBackOnceTextSetFromElsewhereClearsThem() throws {
        let view = CodeEditor.EditorView()
        let manager = try #require(view.undoManager)
        view.text = "<p>a</p>"
        view.mirror(canUndo: true, canRedo: true, force: true)
        view.text = "<p>b</p>"
        #expect(!manager.canUndo, "Runestone clears its undo as the text is set")
        view.mirror(canUndo: true, canRedo: true)
        #expect(manager.canUndo && manager.canRedo)
    }

    /// Review #68: text set by replacing what differs leaves no step of Runestone's, only the session's.
    @Test func textShownFromElsewhereLeavesOnlyTheSessionsSteps() async throws {
        let view = CodeEditor.EditorView()
        let manager = try #require(view.undoManager)
        var undone = 0
        view.undo = { undone += 1 }
        view.text = "<p>a</p>"
        view.mirror(canUndo: true, canRedo: false, force: true)
        view.show("<p>b</p>", followingChange: true, canUndo: true, canRedo: false)
        #expect(manager.canUndo && !manager.canRedo)
        manager.undo()
        try await Task.sleep(for: .milliseconds(50))
        #expect(undone == 1 && view.text == "<p>b</p>", "Runestone undid its own step")
        #expect(!manager.canUndo)
    }

    /// #68: a save problem's line opens with the cursor on it and the line in sight, and past the end, on the last line.
    @Test func goingToALinePutsTheCursorThereInSight() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let view = CodeEditor.EditorView()
        view.text = (1...300).map { "<p>line \($0)</p>" }.joined(separator: "\n")
        var arrivals = 0
        view.go(toLine: 200) { arrivals += 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(arrivals == 0, "It isn't on screen yet")

        view.frame = window.bounds
        window.addSubview(view)
        window.isHidden = false
        try await eventually { arrivals == 1 }
        func lineAtCursor() -> String {
            let text = view.text as NSString
            return text.substring(with: text.lineRange(for: NSRange(location: view.selectedRange.location, length: 0)))
                .trimmingCharacters(in: .newlines)
        }
        #expect(lineAtCursor() == "<p>line 200</p>" && view.selectedRange.length == 0)
        let caret = view.caretRect(for: try #require(view.selectedTextRange?.start))
        let shown = CGRect(origin: view.contentOffset, size: CGSize(width: 600, height: 200))
        #expect(shown.contains(CGPoint(x: 1, y: caret.midY)), "\(caret) isn't in the upper half, \(shown)")

        view.go(toLine: 999) { arrivals += 1 }
        try await eventually { arrivals == 2 }
        #expect(lineAtCursor() == "<p>line 300</p>")
        view.go(toLine: 1) { arrivals += 1 }
        try await eventually { arrivals == 3 }
        #expect(lineAtCursor() == "<p>line 1</p>" && view.contentOffset.y <= 0)
    }

    /// QA #68: a line near the end isn't left behind the keyboard, nor the note over the text's foot.
    @Test func theLastLineGoneToStaysInSightAsTheKeyboardComesUp() async throws {
        let (view, window) = onScreen()
        defer { window.isHidden = true }
        var arrived = false
        view.go(toLine: 300) { arrived = true }
        try await eventually { arrived }
        view.frame.size.height = 180
        view.layoutIfNeeded()
        let caret = view.caretRect(for: try #require(view.selectedTextRange?.start))
        let clear = CGRect(origin: view.contentOffset, size: CGSize(width: 600, height: 180 - 50))
        #expect(clear.contains(CGPoint(x: 1, y: caret.minY)) && clear.contains(CGPoint(x: 1, y: caret.maxY)), "\(caret) isn't in \(clear)")
    }

    /// QA #68: text an undo sets far down a long file shows at once, where the user was, with the cursor at the change.
    @Test func textSetFromElsewhereFarDownStaysInSight() async throws {
        let (view, window) = onScreen()
        defer { window.isHidden = true }
        var arrived = false
        view.go(toLine: 290) { arrived = true }
        try await eventually { arrived }
        let (before, offset, cursor) = (view.text, view.contentOffset, view.selectedRange)
        view.insertText("x😀")
        view.show(before, followingChange: true, canUndo: false, canRedo: true)
        view.layoutIfNeeded()
        #expect(view.text == before && view.selectedRange == cursor)
        #expect(abs(view.contentOffset.y - offset.y) < 1, "It scrolled from \(offset) to \(view.contentOffset)")
        let shown = ink(in: view)
        #expect(shown > 500, "Only \(shown) dark pixels show")
        // Only part of a character changes, and line breaks that Runestone would rewrite.
        for text in ["a😀b", "a😁b", "", "a\r\nb", "a\nb", "a\rb\u{301}"] {
            view.show(text, followingChange: true, canUndo: false, canRedo: false)
            #expect(view.text == text)
        }
    }

    /// Review #68: line breaks Runestone rewrites are set with the whole text, which stays in sight too.
    @Test func mixedLineBreaksUndoneFarDownStayInSight() async throws {
        let (view, window) = onScreen()
        defer { window.isHidden = true }
        let mixed = view.text.replacingOccurrences(of: "\n<p>line 29", with: "\r\n<p>line 29")
        view.text = mixed
        var arrived = false
        view.go(toLine: 290) { arrived = true }
        try await eventually { arrived }
        let cut = (mixed as NSString).range(of: "</p>\r\n<p>line 291")
        view.replace(cut, withText: "")
        view.show(mixed, followingChange: true, canUndo: false, canRedo: true)
        view.layoutIfNeeded()
        #expect(view.text == mixed && ink(in: view) > 500, "No text shows")
        #expect(view.selectedRange.location == cut.upperBound)
        let caret = view.caretRect(for: try #require(view.selectedTextRange?.start))
        #expect(view.bounds.contains(CGPoint(x: caret.midX, y: caret.midY)), "\(caret) isn't in \(view.bounds)")
    }

    /// QA #68: the cursor goes right after what an undo puts back, though what follows starts the same way.
    @Test func theCursorGoesRightAfterWhatAnUndoPutsBack() {
        let view = CodeEditor.EditorView()
        for (before, cut) in [("<p>a😀</p>", "😀"), ("<i>x</i><p>y</p>", "<i>x</i>"), ("a\nb\nb", "b\n"), ("aaaa", "a"), ("e\u{301}", "\u{301}")] {
            let range = (before as NSString).range(of: cut, options: .literal)
            view.text = before
            view.replace(range, withText: "")
            let after = view.text
            view.show(before, followingChange: true, canUndo: false, canRedo: true)
            #expect(view.text == before && view.selectedRange == NSRange(location: range.upperBound, length: 0), "\(before) \(cut)")
            view.show(after, followingChange: true, canUndo: true, canRedo: false)
            #expect(view.text == after && view.selectedRange == NSRange(location: range.location, length: 0), "\(after) \(cut)")
        }
    }

    /// Review #68: a rename that rewrites a link in the open file leaves the cursor and the scrolling where they are.
    @Test func aChangeElsewhereLeavesTheCursorOnItsText() async throws {
        let (view, window) = onScreen()
        defer { window.isHidden = true }
        var arrived = false
        view.go(toLine: 200) { arrived = true }
        try await eventually { arrived }
        let (cursor, offset) = (view.selectedRange, view.contentOffset)
        view.show(view.text.replacingOccurrences(of: "<p>line 3 ", with: "<p>line three "),
                  followingChange: false, canUndo: true, canRedo: false)
        view.layoutIfNeeded()
        #expect(view.selectedRange == NSRange(location: cursor.location + 4, length: 0))
        #expect(abs(view.contentOffset.y - offset.y) < 1)
        view.show(view.text + "\n<p>more</p>", followingChange: false, canUndo: true, canRedo: false)
        #expect(view.selectedRange == NSRange(location: cursor.location + 4, length: 0))
    }

    /// Review #68: so does one that rewrites links on both sides of the cursor, in lines that wrap.
    @Test func linksRewrittenAroundTheCursorLeaveItAndTheTextInSight() async throws {
        let (view, window) = onScreen()
        defer { window.isHidden = true }
        // Every line laid out, as after scrolling through it.
        for line in stride(from: 1, through: 300, by: 10) { try await go(view, to: line) }
        try await go(view, to: 200)
        func caretInView() -> CGFloat { view.selectedTextRange.map { view.caretRect(for: $0.start).minY - view.contentOffset.y } ?? -1 }
        let (cursor, height) = (view.selectedRange, caretInView())
        var text = view.text
        for line in [3, 150, 199, 290] { text = text.replacing("<p>line \(line) ", with: "<p>line number \(line) ") }
        view.show(text, followingChange: false, canUndo: true, canRedo: false)
        #expect(view.text == text && view.selectedRange == NSRange(location: cursor.location + 21, length: 0))
        #expect(abs(caretInView() - height) < 2, "The line moved from \(height) to \(caretInView())")
        #expect(ink(in: view) > 500)
    }

    /// Review #68: so does a rename in a file of mixed line breaks, which Runestone sets as a whole.
    @Test func linksRewrittenAmongMixedLineBreaksLeaveTheTextInSight() async throws {
        let (view, window) = onScreen()
        defer { window.isHidden = true }
        view.text = view.text.replacingOccurrences(of: "\n<p>line 1", with: "\r\n<p>line 1")
        for line in stride(from: 1, through: 300, by: 10) { try await go(view, to: line) }
        try await go(view, to: 200)
        func caretInView() -> CGFloat { view.selectedTextRange.map { view.caretRect(for: $0.start).minY - view.contentOffset.y } ?? -1 }
        let (cursor, height) = (view.selectedRange, caretInView())
        let text = view.text.replacing("<p>line 3 ", with: "<p>line three ").replacing("<p>line 290 ", with: "<p>line 9 ")
        view.show(text, followingChange: false, canUndo: true, canRedo: false)
        #expect(view.text == text && view.selectedRange == NSRange(location: cursor.location + 4, length: 0))
        #expect(abs(caretInView() - height) < 2, "The line moved from \(height) to \(caretInView())")
        #expect(ink(in: view) > 500, "No text shows")
    }

    /// Review #68: a rename that rewrites hundreds of links doesn't hold the editor up, and the text stays in place.
    @Test func hundredsOfLinksAreRewrittenAtOnce() async throws {
        let (view, window) = onScreen(lines: 1000)
        defer { window.isHidden = true }
        try await go(view, to: 700)
        let cursor = view.selectedRange.location
        let text = view.text.replacing("<p>line ", with: "<p>row ")
        final class Changes: TextViewDelegate {
            var count = 0
            func textViewDidChange(_ view: TextView) { count += 1 }
        }
        let changes = Changes()
        view.editorDelegate = changes
        view.show(text, followingChange: false, canUndo: true, canRedo: false)
        #expect(view.text == text && view.selectedRange.location == cursor - 699)
        let caret = view.selectedTextRange.map { view.caretRect(for: $0.start).minY - view.contentOffset.y } ?? -1
        #expect(caret > 0 && caret < 200, "The cursor is at \(caret)")
        #expect(ink(in: view) > 500, "No text shows")
        #expect(changes.count == 1, "Runestone parses and lays out after each of \(changes.count) changes")
    }

    /// QA #68: UIKit delivers the keys still waiting as the text tells it that it will change, here ones that type and
    /// ones that delete. The text then shown is still the one set, in sight.
    @Test(arguments: [false, true]) func keysThatArriveAsTheTextIsSetLeaveItInSight(deleting: Bool) async throws {
        final class Keys: NSObject, UITextInputDelegate {
            var press: (() -> Void)?
            func selectionWillChange(_ input: UITextInput?) {
                let waiting = press
                press = nil
                waiting?()
            }
            func selectionDidChange(_ input: UITextInput?) {}
            func textWillChange(_ input: UITextInput?) {}
            func textDidChange(_ input: UITextInput?) {}
            @available(iOS 18.4, *)
            func conversationContext(_ context: UIConversationContext?, didChange input: UITextInput?) {}
        }
        let (view, window) = onScreen()
        defer { window.isHidden = true }
        try await go(view, to: 290)
        let (before, offset) = (view.text, view.contentOffset)
        view.insertText("abc")
        let keys = Keys()
        let input = try #require(view.textInput as? UITextInput)
        input.inputDelegate = keys
        keys.press = {
            if deleting { for _ in 0..<40 { input.deleteBackward() } } else { input.insertText("def\ng") }
        }
        view.show(before, followingChange: true, canUndo: false, canRedo: true)
        view.layoutIfNeeded()
        #expect(keys.press == nil && view.text == before)
        #expect(abs(view.contentOffset.y - offset.y) < 40, "It scrolled from \(offset) to \(view.contentOffset)")
        #expect(ink(in: view) > 500, "No text shows")
    }

    private func go(_ view: CodeEditor.EditorView, to line: Int) async throws {
        var arrived = false
        view.go(toLine: line) { arrived = true }
        try await eventually { arrived }
    }

    /// Review #68: the mark covers the line at another text size, and with a margin that a tenth line widens.
    @Test func theMarkCoversTheLineAtAnotherSizeAndMargin() async throws {
        func editor(_ text: String, _ size: DynamicTypeSize) -> some View {
            CodeEditor(text: .constant(text), language: .html, label: "", isEditable: true, markedLine: 2,
                       undo: {}, redo: {}, canUndo: false, canRedo: false)
                .environment(\.dynamicTypeSize, size)
        }
        func marked(_ steps: [(text: String, size: DynamicTypeSize)]) async throws -> Int {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 1400))
            defer { window.isHidden = true }
            let host = UIHostingController(rootView: editor(steps[0].text, steps[0].size))
            window.rootViewController = host
            window.isHidden = false
            for step in steps {
                host.rootView = editor(step.text, step.size)
                try await Task.sleep(for: .milliseconds(300))
                window.layoutIfNeeded()
            }
            return pixels(of: window).count { $0.0 > 230 && $0.1 < 215 && $0.1 > 150 && $0.2 < 215 }
        }
        let words = String(repeating: "words that wrap ", count: 12)
        let nine = (1...9).map { $0 == 2 ? "<p>\(words)</p>" : "<p>\($0)</p>" }.joined(separator: "\n")
        let atOnce = try await marked([(nine, .xxxLarge)])
        let grown = try await marked([(nine, .large), (nine, .xxxLarge)])
        #expect(atOnce > 5000 && abs(grown - atOnce) < atOnce / 50, "\(grown) marked pixels, not \(atOnce)")
        let hundred = nine + String(repeating: "\n", count: 991)
        let opened = try await marked([(hundred, .large)])
        let widened = try await marked([(nine, .large), (hundred, .large)])
        #expect(opened > 5000 && abs(widened - opened) < opened / 50, "\(widened) marked pixels, not \(opened)")
    }

    /// Review #68: the last line can come as far up in a view that grew or shrank, as with the keyboard, as in one that
    /// opened at that height.
    @Test func theRoomBelowTheLastLineFollowsTheHeight() async throws {
        let (view, window) = onScreen(lines: 3, height: 500)
        defer { window.isHidden = true }
        for height in [500, 900, 300, 500] as [CGFloat] {
            view.frame.size.height = height
            for _ in 0..<3 {
                view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            // The text's own height stays, about 420 points, and five sixths of the view's comes below it.
            let text = view.contentSize.height - height * 5 / 6
            let opened = onScreen(lines: 3, height: height)
            opened.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            opened.view.layoutIfNeeded()
            opened.window.isHidden = true
            #expect(abs(view.contentSize.height - opened.view.contentSize.height) < 1, "\(text) points of text at \(height)")
        }
    }

    /// QA #68: the mark covers the line's text however it wraps again.
    @Test func theMarkCoversTheWholeLineAfterItWrapsAgain() async throws {
        let (view, window) = onScreen(lines: 3)
        defer { window.isHidden = true }
        let line = try #require(CodeLanguage.range(ofLine: 2, in: view.text))
        view.highlightedRanges = [HighlightedRange(id: "mark", range: line, color: .red)]
        view.layoutIfNeeded()
        for width in [300, 600] as [CGFloat] {
            view.frame.size.width = width
            view.layoutIfNeeded()
            let marked = red(in: view)
            let fresh = onScreen(lines: 3)
            fresh.view.frame.size.width = width
            fresh.view.layoutIfNeeded()
            fresh.view.highlightedRanges = [HighlightedRange(id: "mark", range: line, color: .red)]
            fresh.view.layoutIfNeeded()
            let whole = red(in: fresh.view)
            fresh.window.isHidden = true
            #expect(whole > 1000 && abs(marked - whole) < whole / 50, "\(marked) red pixels at \(width), not \(whole)")
        }
    }

    /// An editor of lines that wrap, on screen, 600 points wide, and the window that holds it.
    private func onScreen(lines: Int = 300, height: CGFloat = 400) -> (view: CodeEditor.EditorView, window: UIWindow) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: height))
        let view = CodeEditor.EditorView()
        view.frame = window.bounds
        view.backgroundColor = .white
        view.isLineWrappingEnabled = true
        let words = String(repeating: "words that wrap ", count: 20)
        view.text = (1...lines).map { "<p>line \($0) \(words)</p>" }.joined(separator: "\n")
        window.addSubview(view)
        window.isHidden = false
        return (view, window)
    }

    /// How many dark pixels the view shows.
    private func ink(in view: UIView) -> Int { pixels(of: view).count { max($0.0, $0.1, $0.2) < 100 } }
    /// How many red pixels the view shows.
    private func red(in view: UIView) -> Int { pixels(of: view).count { $0.0 > 200 && $0.1 < 100 && $0.2 < 100 } }

    private func pixels(of view: UIView) -> [(UInt8, UInt8, UInt8)] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // The layers themselves: a snapshot of a window no app shows is empty.
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { context in
            UIColor.white.setFill()
            context.fill(view.bounds)
            view.layer.render(in: context.cgContext)
        }.cgImage!
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return stride(from: 0, to: bytes.count, by: 4).map { (bytes[$0], bytes[$0 + 1], bytes[$0 + 2]) }
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(condition())
    }

    /// Each language's grammar is made once, and a page's `<style>` gets CSS and nothing else.
    @Test func grammarsAreMadeOnceAndInjectOnlyCSS() {
        #expect(Grammars.language(.html) === Grammars.language(.html))
        #expect(Grammars.shared.treeSitterLanguage(named: "css") === Grammars.language(.css))
        #expect(Grammars.shared.treeSitterLanguage(named: "javascript") == nil)
        #expect(Grammars.shared.treeSitterLanguage(named: "html") == nil)
    }
}
#endif
