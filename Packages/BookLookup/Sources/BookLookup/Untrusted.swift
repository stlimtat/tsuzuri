import Foundation

/// Catalog responses are untrusted input (ADR 0009). Every string on its way into a candidate passes through here:
/// markup stripped, entities decoded, control and bidi-override characters removed, whitespace collapsed and the
/// length capped in characters. A field left empty is absent.
enum Untrusted {
    static func title(_ raw: String?) -> String? { line(raw, limit: 500) }
    static func name(_ raw: String?) -> String? { line(raw, limit: 200) }
    static func publisher(_ raw: String?) -> String? { line(raw, limit: 200) }
    static func subject(_ raw: String?) -> String? { line(raw, limit: 200) }

    /// Plain text that keeps line breaks, and paragraphs as blank lines.
    static func description(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let lines = plainText(raw).split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        return capped(lines.joined(separator: "\n").replacing(/\n{3,}/, with: "\n\n"), limit: 10_000)
    }

    /// The first values `transform` keeps, up to a cap on how many a list field (authors, subjects) holds.
    static func list<Element, Value>(_ elements: [Element], _ transform: (Element) -> Value?) -> [Value] {
        var values: [Value] = []
        for element in elements {
            guard values.count < 20 else { break }
            if let value = transform(element) { values.append(value) }
        }
        return values
    }

    /// An https URL on `host`, or nil. A catalog names its cover by URL, and any other URL could send the device
    /// anywhere.
    static func coverURL(_ text: String?, host: String) -> URL? {
        guard let text, let components = URLComponents(string: text), components.scheme == "https",
              components.host == host, components.port == nil, components.user == nil, components.password == nil
        else { return nil }
        return components.url
    }

    /// A catalog's MARC or ISO 639-2 language code ("eng", "fre", "jpn") as the BCP 47 tag EPUB uses ("en", "fr",
    /// "ja").
    static func languageTag(_ code: String?) -> String? {
        guard let code, code.wholeMatch(of: /[A-Za-z]{2,3}/) != nil else { return nil }
        let tag = Locale.canonicalLanguageIdentifier(from: code.lowercased())
        return tag.wholeMatch(of: /[a-z]{2,3}/) != nil && Locale.LanguageCode(tag).isISOLanguage ? tag : nil
    }

    /// The first four-digit year in a catalog's free-text date, such as "2003", "May 2003" or "1893?".
    static func year(_ text: String?) -> Int? {
        text?.firstMatch(of: /(?:^|[^0-9])([0-9]{4})(?![0-9])/).flatMap { Int($0.output.1) }
    }

    private static func line(_ raw: String?, limit: Int) -> String? {
        raw.flatMap { capped(plainText($0).split(whereSeparator: \.isWhitespace).joined(separator: " "), limit: limit) }
    }

    private static func capped(_ text: String, limit: Int) -> String? {
        let capped = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return capped.isEmpty ? nil : capped
    }

    /// Markup is removed on both sides of decoding entities, so markup hidden behind one level of encoding
    /// (`&lt;script&gt;`) goes too.
    private static func plainText(_ raw: String) -> String {
        let text = withoutMarkup(decodingEntities(withoutMarkup(raw.replacing("\r\n", with: "\n"))))
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { !isHidden($0) }))
    }

    private static func withoutMarkup(_ text: String) -> String {
        text.replacing(/(?is)<(script|style)\b.*?<\/\1\s*>/, with: "")
            .replacing(/(?i)<br\s*\/?>/, with: "\n")
            .replacing(/(?i)<\/p\s*>/, with: "\n\n")
            .replacing(/<\/?[A-Za-z!?][^>]*>/, with: "")
    }

    private static func decodingEntities(_ text: String) -> String {
        text.replacing(/&(#[0-9]{1,7}|#[xX][0-9A-Fa-f]{1,6}|amp|lt|gt|quot|apos|nbsp);/) { match -> String in
            switch match.output.1 {
            case "amp": return "&"
            case "lt": return "<"
            case "gt": return ">"
            case "quot": return "\""
            case "apos": return "'"
            case "nbsp": return " "
            case let number:
                let hex = number.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
                let value = UInt32(number.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10)
                return value.flatMap(Unicode.Scalar.init).map { String($0) } ?? ""
            }
        }
    }

    /// Control characters other than line breaks and tabs, and the bidi embeddings, overrides and isolates that can
    /// make text display in an order other than the one it is stored in.
    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "\n" || scalar == "\t" { return false }
        return scalar.properties.generalCategory == .control || (0x202A...0x202E).contains(scalar.value)
            || (0x2066...0x2069).contains(scalar.value)
    }
}

/// A JSON object read leniently: a field of an unexpected type reads as missing, so one odd value in a catalog's
/// answer costs that field rather than the whole answer.
struct JSONObject {
    let fields: [String: Any]

    init?(_ value: Any?) {
        guard let fields = value as? [String: Any] else { return nil }
        self.fields = fields
    }

    /// Parses a catalog's answer, which must be JSON at the top level.
    static func parse(_ data: Data, from catalog: Catalog) throws(LookupError) -> Any {
        do { return try JSONSerialization.jsonObject(with: data) } catch { throw .malformedResponse(catalog) }
    }

    subscript(key: String) -> JSONObject? { JSONObject(fields[key]) }

    func string(_ key: String) -> String? { fields[key] as? String }

    func int(_ key: String) -> Int? { fields[key] as? Int }

    /// An array of strings, or a lone string.
    func strings(_ key: String) -> [String] {
        (fields[key] as? [Any])?.compactMap { $0 as? String } ?? string(key).map { [$0] } ?? []
    }

    /// An array of objects, or a lone object, as ONIX in JSON gives either.
    func objects(_ key: String) -> [JSONObject] {
        (fields[key] as? [Any])?.compactMap(JSONObject.init) ?? self[key].map { [$0] } ?? []
    }
}
