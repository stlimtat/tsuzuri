import ComicStructure

/// The editors of the book Works whose pages are pushed over the Library, by Work: a Work's details and its files share
/// one. A reference, so a destination a page declared finds the editor of the Work it is pushed for: SwiftUI keeps the
/// first such declaration it saw, with what it captured (QA #65).
@MainActor final class BookEditors {
    private var editors: [Work.ID: BookEditor] = [:]
    /// The Work each pushed page shows, in order.
    private var pages: [Work.ID] = []

    subscript(id: Work.ID) -> BookEditor? { editors[id] }

    /// `count` pages of `editor`'s Work were pushed, which show it.
    func open(_ editor: BookEditor, pages count: Int) {
        editors[editor.id] = editor
        pages += repeatElement(editor.id, count: count)
    }

    /// The pages pushed are the first `count`: a Work no page shows any more loses its editor.
    func pagesRemain(_ count: Int) {
        pages = Array(pages.prefix(count))
        let shown = Set(pages)
        editors = editors.filter { shown.contains($0.key) }
    }
}
