import ComicStructure
import Foundation
import Testing

@Suite struct LibraryQueryTests {
    private static func day(_ n: Int) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + Double(n) * 86_400) }

    private static func book(_ title: String, by authors: [String] = [], added day: Int) -> Work {
        Work(createdAt: Self.day(day), kind: .book, title: title, readingDirection: .leftToRight,
             book: BookSummary(authors: authors))
    }

    private static func comic(_ title: String, added day: Int) -> Work {
        Work(createdAt: Self.day(day), kind: .comic, title: title, readingDirection: .rightToLeft)
    }

    private let kokoro = book("Kokoro", by: ["Natsume Sōseki"], added: 2)
    private let rashomon = book("Rashōmon", by: ["Akutagawa Ryūnosuke"], added: 0)
    private let anthology = book("Ten Stories", by: ["Akutagawa Ryūnosuke", "Natsume Sōseki"], added: 4)
    private let market = comic("Night Market", added: 1)
    private let volume2 = comic("Harbor 2", added: 3)
    private let volume10 = comic("Harbor 10", added: 5)
    private var library: [Work] { [kokoro, rashomon, anthology, market, volume2, volume10] }

    private func titles(_ query: LibraryQuery, lastOpened: [Work.ID: Date] = [:]) -> [String] {
        query.apply(to: library, lastOpened: lastOpened).map(\.title)
    }

    @Test func sortingByTitleIsAlphabeticalWithNumbersByValue() {
        #expect(titles(LibraryQuery(sort: .title))
                == ["Harbor 2", "Harbor 10", "Kokoro", "Night Market", "Rashōmon", "Ten Stories"])
    }

    @Test func recentlyAddedPutsTheNewestFirst() {
        #expect(titles(LibraryQuery(sort: .recentlyAdded))
                == ["Harbor 10", "Ten Stories", "Harbor 2", "Kokoro", "Night Market", "Rashōmon"])
    }

    @Test func recentlyOpenedPutsTheLastOpenedFirstThenTheRestNewestFirst() {
        let opened = [rashomon.id: Self.day(10), market.id: Self.day(12)]

        #expect(titles(LibraryQuery(sort: .recentlyOpened), lastOpened: opened)
                == ["Night Market", "Rashōmon", "Harbor 10", "Ten Stories", "Harbor 2", "Kokoro"])
    }

    @Test func equalTitlesKeepTheNewestFirstWhateverTheInputOrder() {
        let older = Self.comic("Sample Work", added: 0)
        let newer = Self.comic("Sample Work", added: 1)

        #expect(LibraryQuery().apply(to: [older, newer], lastOpened: [:]).map(\.id) == [newer.id, older.id])
        #expect(LibraryQuery().apply(to: [newer, older], lastOpened: [:]).map(\.id) == [newer.id, older.id])
    }

    @Test func theKindFilterShowsOnlyThatKind() {
        #expect(titles(LibraryQuery(kind: .book)) == ["Kokoro", "Rashōmon", "Ten Stories"])
        #expect(titles(LibraryQuery(kind: .comic)) == ["Harbor 2", "Harbor 10", "Night Market"])
    }

    @Test func searchMatchesTheTitleOrAnAuthorIgnoringCaseAndDiacritics() {
        #expect(titles(LibraryQuery(search: "harbor")) == ["Harbor 2", "Harbor 10"])
        #expect(titles(LibraryQuery(search: "soseki")) == ["Kokoro", "Ten Stories"])
        #expect(titles(LibraryQuery(search: "RASHOMON")) == ["Rashōmon"])
    }

    @Test func everySearchWordMustMatchSomewhereInTheWork() {
        #expect(titles(LibraryQuery(search: "akutagawa natsume")) == ["Ten Stories"])
        #expect(titles(LibraryQuery(search: "kokoro akutagawa")).isEmpty)
    }

    @Test func aBlankSearchMatchesEveryWork() {
        #expect(titles(LibraryQuery(search: " \n\u{3000}")).count == library.count)
    }

    @Test func japaneseSearchMatchesPartOfANameAndIdeographicSpacesSeparateWords() {
        let work = Self.book("こころ", by: ["夏目漱石"], added: 0)

        #expect(LibraryQuery(search: "漱石").apply(to: [work], lastOpened: [:]) == [work])
        #expect(LibraryQuery(search: "夏目\u{3000}こころ").apply(to: [work], lastOpened: [:]) == [work])
    }

    @Test func aComicIsFoundByItsTitleOnly() {
        #expect(titles(LibraryQuery(search: "market")) == ["Night Market"])
    }

    @Test func filterSearchAndSortCombine() {
        let query = LibraryQuery(sort: .recentlyAdded, kind: .book, search: "akutagawa")

        #expect(titles(query) == ["Ten Stories", "Rashōmon"])
    }
}

/// App storage of its own, as a fresh install has.
func emptyDefaults() -> UserDefaults {
    let name = "TsuzuriTests-\(UUID())"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@Suite struct LastOpenedStoreTests {
    @Test func aWorkNeverOpenedHasNoDate() {
        #expect(LastOpenedStore(defaults: emptyDefaults()).dates().isEmpty)
    }

    @Test func openingRecordsTheDateAndReopeningReplacesIt() {
        let store = LastOpenedStore(defaults: emptyDefaults())
        let id = UUID()

        store.record(id, openedAt: Date(timeIntervalSince1970: 100))
        store.record(id, openedAt: Date(timeIntervalSince1970: 200))

        #expect(store.dates() == [id: Date(timeIntervalSince1970: 200)])
    }

    @Test func datesSurviveANewStoreOnTheSameStorage() {
        let defaults = emptyDefaults()
        let (first, second) = (UUID(), UUID())
        LastOpenedStore(defaults: defaults).record(first, openedAt: Date(timeIntervalSince1970: 100))
        LastOpenedStore(defaults: defaults).record(second, openedAt: Date(timeIntervalSince1970: 200))

        #expect(LastOpenedStore(defaults: defaults).dates()
                == [first: Date(timeIntervalSince1970: 100), second: Date(timeIntervalSince1970: 200)])
    }

    @Test func forgettingAWorkRemovesOnlyItsDate() {
        let store = LastOpenedStore(defaults: emptyDefaults())
        let (kept, deleted) = (UUID(), UUID())
        store.record(kept, openedAt: Date(timeIntervalSince1970: 100))
        store.record(deleted, openedAt: Date(timeIntervalSince1970: 200))

        store.forget(deleted)

        #expect(store.dates() == [kept: Date(timeIntervalSince1970: 100)])
    }

    @Test func entriesThatAreNotAWorkIDAndADateAreSkipped() {
        let defaults = emptyDefaults()
        let id = UUID()
        defaults.set(["not-a-uuid": Date(), UUID().uuidString: "yesterday", id.uuidString: Date(timeIntervalSince1970: 5)],
                     forKey: LastOpenedStore.key)

        #expect(LastOpenedStore(defaults: defaults).dates() == [id: Date(timeIntervalSince1970: 5)])
    }
}
