import ComicStructure
import Foundation

enum LibrarySort: String, CaseIterable, Sendable {
    /// A to Z by `Work.title`, with numbers compared by value ("Vol. 2" before "Vol. 10"), as Finder sorts.
    case title
    /// Newest `createdAt` first.
    case recentlyAdded
    /// Most recently opened on this device first, then the Works never opened here, newest first.
    case recentlyOpened
}

/// Which Works the Library shows, and in what order.
struct LibraryQuery: Equatable, Sendable {
    var sort = LibrarySort.title
    /// Nil shows every kind.
    var kind: WorkKind?
    /// Every word must appear in the Work's title or one of its book authors, ignoring case and diacritics.
    /// Blank matches every Work.
    var search = ""

    /// `lastOpened` is when this device last opened each Work.
    func apply(to works: [Work], lastOpened: [Work.ID: Date]) -> [Work] {
        let words = search.split(whereSeparator: \.isWhitespace)
        return works
            .filter { work in
                guard kind == nil || work.kind == kind else { return false }
                let fields = [work.title] + (work.book?.authors ?? [])
                return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
            }
            .sorted { precedes($0, $1, lastOpened: lastOpened) }
    }

    /// Ties fall back to newest first, then to the ID, so the order never depends on the store's order.
    private func precedes(_ a: Work, _ b: Work, lastOpened: [Work.ID: Date]) -> Bool {
        switch sort {
        case .title:
            let order = a.title.localizedStandardCompare(b.title)
            if order != .orderedSame { return order == .orderedAscending }
        case .recentlyOpened:
            let (x, y) = (lastOpened[a.id] ?? .distantPast, lastOpened[b.id] ?? .distantPast)
            if x != y { return x > y }
        case .recentlyAdded:
            break
        }
        if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
        return a.id.uuidString < b.id.uuidString
    }
}
