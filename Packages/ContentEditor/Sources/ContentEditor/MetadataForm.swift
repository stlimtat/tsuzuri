import EPUBCore
import Foundation

/// A field of the metadata form that text is typed into, by its place where a book has several.
public enum MetadataField: Hashable, Sendable {
    case title, sortTitle, seriesName, seriesNumber, publisher, date, description
    case isbn(Int), authorName(Int), authorSortName(Int), contributorName(Int), contributorSortName(Int), subject(Int)
}

/// What the form holds: the metadata, and the text of the series number's field, which need not be a number.
public struct MetadataFormValues: Equatable, Sendable {
    public var metadata: BookMetadata {
        didSet {
            let number = metadata.series?.number
            if metadata.series == nil || number != oldValue.series?.number { seriesNumberText = SeriesNumber.text(number) }
        }
    }
    /// As typed, such as "2.", until the number is set in another way.
    public private(set) var seriesNumberText: String

    public init(_ metadata: BookMetadata) {
        self.metadata = metadata
        seriesNumberText = SeriesNumber.text(metadata.series?.number)
    }

    public mutating func setSeriesNumber(_ text: String) {
        metadata.series?.number = SeriesNumber.isTypable(text) ? SeriesNumber.value(text) : nil
        seriesNumberText = text
    }

    /// The text stands for no number, though the book has a series it would be the number in.
    public var isSeriesNumberInvalid: Bool {
        guard let series = metadata.series, !series.name.allSatisfy(\.isWhitespace) else { return false }
        return series.number == nil && !seriesNumberText.allSatisfy(\.isWhitespace)
    }
}

/// A book's number in its series, as typed and shown.
public enum SeriesNumber {
    /// Whether `text` is a number or the start of one: digits with at most one decimal separator, "." or ",", and an
    /// optional leading minus. Full-width digits count, as a Japanese keyboard types them.
    public static func isTypable(_ text: String) -> Bool { plain(text).wholeMatch(of: /-?[0-9]*[.,]?[0-9]*/) != nil }

    public static func value(_ text: String) -> Decimal? {
        let plain = plain(text)
        guard plain.contains(where: \.isNumber) else { return nil }
        return Decimal(string: plain.replacing(",", with: "."), locale: Locale(identifier: "en_US_POSIX"))
    }

    public static func text(_ number: Decimal?, locale: Locale = .current) -> String {
        number?.formatted(.number.grouping(.never).precision(.fractionLength(0...)).locale(locale)) ?? ""
    }

    private static func plain(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespaces)
    }
}

extension BookMetadata {
    /// Without the ISBNs whose field is empty, and the rest without spaces around them.
    public var forSaving: BookMetadata {
        var metadata = self
        metadata.identifiers = identifiers.compactMap { identifier in
            guard identifier.isISBN else { return identifier }
            var identifier = identifier
            identifier.isbnText = identifier.isbnText.trimmingCharacters(in: .whitespacesAndNewlines)
            return identifier.isbnText.isEmpty ? nil : identifier
        }
        return metadata
    }
}

extension BookMetadata.Identifier {
    private static let isbnPrefix = "urn:isbn:"

    /// The ISBN itself. Setting it keeps the `urn:isbn:` form of an identifier written that way.
    public var isbnText: String {
        get { value.lowercased().hasPrefix(Self.isbnPrefix) ? String(value.dropFirst(Self.isbnPrefix.count)) : value }
        set { value = value.prefix(value.count - isbnText.count) + newValue }
    }
}
