import EPUBCore
import Foundation

/// The languages a book can be given, and how any language tag an EPUB states is shown.
enum BookLanguage {
    /// The language tag's name for the user, or the tag itself when it isn't one the system knows.
    static func name(of tag: String, locale: Locale = .current) -> String {
        locale.localizedString(forIdentifier: tag) ?? tag
    }

    /// Every language with a two-letter code, and Chinese in each of its scripts, by name.
    static func choices(locale: Locale = .current) -> [(tag: String, name: String)] {
        let codes = Locale.LanguageCode.isoLanguageCodes.map(\.identifier).filter { $0.count == 2 }
        return (codes + ["zh-Hans", "zh-Hant"]).map { ($0, name(of: $0, locale: locale)) }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }
}

extension MARCRelator {
    /// The roles offered for a contributor, most common in books first.
    static let choices: [MARCRelator] = [
        "trl", "ill", "edt", "aui", "aft", "cov", "art", "pht", "nrt", "adp", "com", "aut",
    ].map(MARCRelator.init(rawValue:))

    /// The role's name, or its MARC code when it isn't one of `choices`.
    var name: String {
        switch rawValue {
        case "trl": String(localized: "Translator")
        case "ill": String(localized: "Illustrator")
        case "edt": String(localized: "Editor")
        case "aui": String(localized: "Introduction")
        case "aft": String(localized: "Afterword")
        case "cov": String(localized: "Cover Designer")
        case "art": String(localized: "Artist")
        case "pht": String(localized: "Photographer")
        case "nrt": String(localized: "Narrator")
        case "adp": String(localized: "Adapter")
        case "com": String(localized: "Compiler")
        case "aut": String(localized: "Author")
        default: rawValue
        }
    }
}
