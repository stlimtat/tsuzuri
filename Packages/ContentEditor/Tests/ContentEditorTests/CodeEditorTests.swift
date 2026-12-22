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

    /// Each language's grammar is made once, also when editors ask from several threads, and a page's `<style>` gets
    /// CSS and nothing else.
    @Test func grammarsAreMadeOnceAndInjectOnlyCSS() async {
        let made = await withTaskGroup(of: ObjectIdentifier.self) { group in
            for _ in 0..<8 { group.addTask { ObjectIdentifier(Grammars.language(.html)) } }
            var made = Set<ObjectIdentifier>()
            for await one in group { made.insert(one) }
            return made
        }
        #expect(made.count == 1)
        #expect(Grammars.shared.treeSitterLanguage(named: "css") === Grammars.language(.css))
        #expect(Grammars.shared.treeSitterLanguage(named: "javascript") == nil)
        #expect(Grammars.shared.treeSitterLanguage(named: "html") == nil)
    }
}
#endif
