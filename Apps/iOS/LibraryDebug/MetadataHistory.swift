import EPUBCore
import Foundation

/// A field of the metadata form that text is typed into, by its place where a book has several.
enum MetadataField: Hashable, Sendable {
    case title, sortTitle, seriesName, seriesNumber, publisher, date, description
    case isbn(Int), authorName(Int), authorSortName(Int), contributorName(Int), contributorSortName(Int), subject(Int)
}

/// The metadata in the form, with the values before and after it for undo and redo. It lives in memory, for as long as
/// the book is open.
struct MetadataHistory: Sendable {
    private(set) var current: BookMetadata
    private var past: [BookMetadata] = []
    private var future: [BookMetadata] = []
    /// The field being typed in: what is typed there until `endTyping` is one step.
    private var typing: MetadataField?

    init(_ metadata: BookMetadata) { current = metadata }

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func record(_ metadata: BookMetadata, typingIn field: MetadataField? = nil) {
        guard metadata != current else { return }
        if field == nil || field != typing { past.append(current) }
        typing = field
        future.removeAll()
        current = metadata
    }

    mutating func endTyping() { typing = nil }

    mutating func undo() {
        guard let previous = past.popLast() else { return }
        future.append(current)
        current = previous
        typing = nil
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(current)
        current = next
        typing = nil
    }

    /// Carries the history over a save: the form now shows the book as the saved EPUB reads, and every other value's
    /// cover is renamed by `cover`, since a save can put new bytes under the name an earlier cover had.
    mutating func settle(as saved: BookMetadata, cover: (BookMetadata.CoverImage?) -> BookMetadata.CoverImage?) {
        func renamed(_ metadata: BookMetadata) -> BookMetadata {
            var metadata = metadata
            metadata.cover = cover(metadata.cover)
            return metadata
        }
        past = past.map(renamed)
        future = future.map(renamed)
        current = saved
        typing = nil
    }
}

extension BookMetadata {
    /// `newer` with the fields that `edited` changed from this value.
    func rebase(_ edited: BookMetadata, onto newer: BookMetadata) -> BookMetadata {
        var result = newer
        func keep<Value: Equatable>(_ field: WritableKeyPath<BookMetadata, Value>) {
            if edited[keyPath: field] != self[keyPath: field] { result[keyPath: field] = edited[keyPath: field] }
        }
        keep(\.title)
        keep(\.sortTitle)
        keep(\.authors)
        keep(\.series)
        keep(\.cover)
        keep(\.identifiers)
        keep(\.publisher)
        keep(\.date)
        keep(\.languages)
        keep(\.description)
        keep(\.subjects)
        keep(\.contributors)
        return result
    }
}

/// A book's number in its series, as typed and shown.
enum SeriesNumber {
    /// Whether `text` is a number or the start of one: digits with at most one decimal separator, "." or ",", and an
    /// optional leading minus. Full-width digits count, as a Japanese keyboard types them.
    static func isTypable(_ text: String) -> Bool { plain(text).wholeMatch(of: /-?[0-9]*[.,]?[0-9]*/) != nil }

    static func value(_ text: String) -> Decimal? {
        let plain = plain(text)
        guard plain.contains(where: \.isNumber) else { return nil }
        return Decimal(string: plain.replacing(",", with: "."), locale: Locale(identifier: "en_US_POSIX"))
    }

    static func text(_ number: Decimal?, locale: Locale = .current) -> String {
        number?.formatted(.number.grouping(.never).precision(.fractionLength(0...)).locale(locale)) ?? ""
    }

    private static func plain(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespaces)
    }
}
