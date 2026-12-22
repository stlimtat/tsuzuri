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
}
#endif
