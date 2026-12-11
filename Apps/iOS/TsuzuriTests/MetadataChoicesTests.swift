import EPUBCore
import Foundation
import Testing

/// The languages and roles the metadata editor offers, and how it shows those an EPUB already states.
@Suite struct MetadataChoicesTests {
    let english = Locale(identifier: "en_US")

    @Test func aLanguageIsShownByNameAndAnUnknownTagAsItIs() {
        #expect(BookLanguage.name(of: "ja", locale: english) == "Japanese")
        #expect(BookLanguage.name(of: "fre", locale: english) == "French")
        #expect(BookLanguage.name(of: "qqq", locale: english) == "qqq")
        #expect(BookLanguage.name(of: "", locale: english) == "")
    }

    @Test func everyLanguageOfferedIsOneTheLibraryRecords() {
        let choices = BookLanguage.choices(locale: english)
        #expect(choices.contains { $0 == ("ja", "Japanese") } && choices.contains { $0.tag == "zh-Hant" })
        #expect(choices.map(\.name) == choices.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        #expect(Set(choices.map(\.tag)).count == choices.count)
        for choice in choices { #expect(BookImporter.sourceLanguage(from: [choice.tag]) != "und", "\(choice)") }
    }

    @Test func everyRoleOfferedHasANameAndAnotherShowsItsCode() {
        #expect(MARCRelator.choices.allSatisfy { $0.name != $0.rawValue })
        #expect(Set(MARCRelator.choices.map(\.name)).count == MARCRelator.choices.count)
        #expect(MARCRelator(rawValue: "bkp").name == "bkp")
    }
}
