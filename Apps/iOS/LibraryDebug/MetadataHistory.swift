import EPUBCore
import Foundation

/// A field of the metadata form that text is typed into, by its place where a book has several.
enum MetadataField: Hashable, Sendable {
    case title, sortTitle, seriesName, seriesNumber, publisher, date, description
    case isbn(Int), authorName(Int), authorSortName(Int), contributorName(Int), contributorSortName(Int), subject(Int)
}

/// What the form holds: the metadata, and the text of the series number's field, which need not be a number.
struct MetadataFormValues: Equatable, Sendable {
    var metadata: BookMetadata {
        didSet {
            let number = metadata.series?.number
            if metadata.series == nil || number != oldValue.series?.number { seriesNumberText = SeriesNumber.text(number) }
        }
    }
    /// As typed, such as "2.", until the number is set in another way.
    private(set) var seriesNumberText: String

    init(_ metadata: BookMetadata) {
        self.metadata = metadata
        seriesNumberText = SeriesNumber.text(metadata.series?.number)
    }

    mutating func setSeriesNumber(_ text: String) {
        metadata.series?.number = SeriesNumber.isTypable(text) ? SeriesNumber.value(text) : nil
        seriesNumberText = text
    }

    /// The text stands for no number, though the book has a series it would be the number in.
    var isSeriesNumberInvalid: Bool {
        guard let series = metadata.series, !series.name.allSatisfy(\.isWhitespace) else { return false }
        return series.number == nil && !seriesNumberText.allSatisfy(\.isWhitespace)
    }
}

/// The form's values, with those before and after them for undo and redo. It lives in memory, for as long as the
/// book is open.
struct MetadataHistory: Sendable {
    private(set) var current: MetadataFormValues
    private var past: [MetadataFormValues] = []
    private var future: [MetadataFormValues] = []
    /// The field being typed in: what is typed there until `endTyping` is one step.
    private var typing: MetadataField?

    init(_ values: MetadataFormValues) { current = values }

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func record(_ values: MetadataFormValues, typingIn field: MetadataField? = nil) {
        guard values != current else { return }
        if field == nil || field != typing { past.append(current) }
        typing = field
        future.removeAll()
        current = values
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
        func renamed(_ values: MetadataFormValues) -> MetadataFormValues {
            var values = values
            values.metadata.cover = cover(values.metadata.cover)
            return values
        }
        past = past.map(renamed)
        future = future.map(renamed)
        current = MetadataFormValues(saved)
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
