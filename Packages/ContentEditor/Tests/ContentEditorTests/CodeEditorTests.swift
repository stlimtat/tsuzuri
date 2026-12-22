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
