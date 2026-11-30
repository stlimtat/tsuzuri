import EPUBCore
import Foundation

/// openBD (https://api.openbd.jp/v1/get), which answers Japanese ISBNs with publishers' ONIX records and a summary.
/// Its `series` is the publisher's imprint line (電撃文庫) and `volume` that line's catalogue number, not the book's
/// series and position, so candidates leave the series empty rather than suggest a wrong one.
enum OpenBD {
    static func url(_ isbn: ISBN) -> URL {
        var components = URLComponents(string: "https://api.openbd.jp/v1/get")!
        components.queryItems = [URLQueryItem(name: "isbn", value: isbn.digits)]
        return components.url!
    }

    /// The one record openBD gives for the ISBN; `[null]` means it has none.
    static func candidates(_ data: Data, isbn: ISBN) throws(LookupError) -> [MetadataCandidate] {
        guard let records = try JSONObject.parse(data, from: .openBD) as? [Any] else {
            throw .malformedResponse(.openBD)
        }
        let candidates = records.compactMap(JSONObject.init).compactMap { candidate($0, isbn: isbn) }
        guard !candidates.isEmpty else { throw .noMatch }
        return candidates
    }

    private static func candidate(_ record: JSONObject, isbn: ISBN) -> MetadataCandidate? {
        let summary = record["summary"]
        let onix = record["onix"]
        let detail = onix?["DescriptiveDetail"]
        let titleText = detail?["TitleDetail"]?.objects("TitleElement")
            .first { $0.string("TitleElementLevel") == "01" }?["TitleText"]
        guard let title = Untrusted.title(titleText?.string("content") ?? summary?.string("title")) else { return nil }

        let people = Untrusted.list(detail?.objects("Contributor") ?? [], person)
        let texts = onix?["CollateralDetail"]?.objects("TextContent") ?? []
        let description = ["03", "02"].lazy.compactMap { type in texts.first { $0.string("TextType") == type } }.first
        let date = w3cDate(summary?.string("pubdate"))
        return MetadataCandidate(
            metadata: BookMetadata(
                title: title,
                sortTitle: Untrusted.title(titleText?.string("collationkey")),
                authors: people.filter { $0.role == .author }
                    .map { BookMetadata.Author(name: $0.name, fileAs: $0.fileAs) },
                identifiers: [BookMetadata.Identifier(value: isbn.digits, scheme: "ISBN")],
                publisher: Untrusted.publisher(summary?.string("publisher")),
                date: date,
                languages: Untrusted.list(detail?.objects("Language") ?? []) {
                    ($0.string("LanguageRole") ?? "01") == "01" ? Untrusted.languageTag($0.string("LanguageCode")) : nil
                },
                description: Untrusted.description(description?.string("Text")),
                contributors: people.filter { $0.role != .author }),
            catalog: .openBD,
            coverURL: Untrusted.coverURL(summary?.string("cover"), host: "cover.openbd.jp"),
            year: date.flatMap { Int($0.prefix(4)) })
    }

    /// ONIX contributor roles (code list 17) as MARC relators. A contributor with no role at all, as library-catalogue
    /// records give, is an author; one with only other roles is credited without a role.
    private static let roles: [String: MARCRelator] = [
        "A01": .author, "A12": .illustrator, "B01": .editor, "B06": MARCRelator(rawValue: "trl"),
    ]

    /// Library catalogues invert names and add life dates ("夏目, 漱石, 1867-1916", "Kafka, Franz"). The name shown puts
    /// the given name first, with no space between Japanese, Chinese or Korean names, and the catalog's reading or the
    /// inverted name becomes the file-as.
    private static func person(_ contributor: JSONObject) -> BookMetadata.Contributor? {
        let personName = contributor["PersonName"]
        guard let inverted = Untrusted.name(personName?.string("content")).flatMap(withoutLifeDates) else { return nil }
        let reading = Untrusted.name(personName?.string("collationkey")).flatMap(withoutLifeDates)
        let codes = contributor.strings("ContributorRole")
        let role = codes.isEmpty ? .author : codes.lazy.compactMap { roles[$0] }.first
        let parts = inverted.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return BookMetadata.Contributor(name: inverted, fileAs: reading, role: role)
        }
        let (family, given) = (parts[0], parts[1])
        let isCJK = (family + given).contains(/[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]/)
        return BookMetadata.Contributor(
            name: isCJK ? family + given : "\(given) \(family)", fileAs: reading ?? "\(family), \(given)", role: role)
    }

    /// The name without trailing life dates (", 1867-1916"), or nil when nothing else is left.
    private static func withoutLifeDates(_ name: String) -> String? {
        let name = name.replacing(/\s*,\s*[0-9]{0,4}-[0-9]{0,4}$/, with: "")
        return name.isEmpty ? nil : name
    }

    /// openBD's publication date ("200403", "2007-09", "20230104") as a W3C date, or nil if it isn't one.
    private static func w3cDate(_ text: String?) -> String? {
        guard let match = text?.wholeMatch(of: /([0-9]{4})(?:-?([0-9]{2})(?:-?([0-9]{2}))?)?/) else { return nil }
        let (year, month, day) = (match.output.1, match.output.2, match.output.3)
        if let month, !(1...12).contains(Int(month) ?? 0) { return nil }
        if let day, !(1...31).contains(Int(day) ?? 0) { return nil }
        return [year, month, day].compactMap { $0 }.joined(separator: "-")
    }
}
