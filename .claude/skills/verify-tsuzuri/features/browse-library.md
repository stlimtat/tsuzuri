# Browse the Library

The Library shows books and comics together as a grid of pictures or a list. A book shows its cover, or a placeholder with its name, above its name and authors; a comic shows its first Page and its Page count. View Options switches grid and list, sorts by name, recently added or recently opened, and shows all Works, books only or comics only. The search field finds Works by name or author.

## Sub-features

- `browse-books` shows each book's cover (Kokoro, Night on the Galactic Railroad) or a placeholder naming it (Rashōmon), with its author.
- `browse-layout` switches between `Grid` and `List`; the choice survives a relaunch.
- `browse-sort` orders by `Name` (the default), `Recently Added` (newest first) and `Recently Opened` (on this device).
- `browse-search` matches every word of the search against a Work's name and authors, ignoring case and accents; nothing matching shows a no-results state.
- `browse-filter` shows `All Works`, `Books` or `Comics`; a filter that hides every Work offers `Show All Works`.
- `browse-large-text` stays usable at the largest accessibility text size: one column, the picture capped, names and authors wrapping.

## How to get to it (user POV)

- Open the app; the Library is the first screen.
- Tap the filter button (View Options) beside `+` at the top right.
- Type in the search field under the title.

## Driving it with verify-tsuzuri

Preconditions:

- `VERIFY_SEED=1 $V launch` (or, on an existing run, a Library emptied of Works and then `VERIFY_SEED=1 $V relaunch`). The Library holds Rashōmon, Sample Work, Kokoro and Night on the Galactic Railroad.

- **Grid.** Run `$V screenshot 01-grid`. Kokoro and Night on the Galactic Railroad show plain two-colour covers, Rashōmon a grey placeholder with its name, Sample Work its Page. In order: Kokoro, Night on the Galactic Railroad, Rashōmon, Sample Work.
- **List.** View Options → `List`. The same four, each a row with a small picture, name and author or `1 Page`. Run `$V screenshot 02-list`, then `$V relaunch`: still a list.
- **Sort.** View Options → `Recently Added`: Night on the Galactic Railroad, Kokoro, Sample Work, Rashōmon. Tap Sample Work, `Done`, then View Options → `Recently Opened`: Sample Work first.
- **Search.** Type `soseki`: only Kokoro. Type `zzz`: the no-results state.
- **Filter.** View Options → `Books`: the three books. `Comics`: Sample Work only. `All Works`: all four.
- **Large text.** `xcrun simctl ui <UDID> content_size accessibility-extra-extra-extra-large`, then `$V screenshot 03-large-text`. Set it back with `content_size large`.
- **Stable-handle check.** Run `$V ui-test testBooksShowTheirAuthors testSortingByNameRecentlyAddedAndRecentlyOpened testSearchFindsWorksByNameOrAuthor testTheKindFilterShowsOnlyBooksOrOnlyComics testTheListShowsTheSameWorksAndStaysAcrossARelaunch testTheLibraryPassesTheAccessibilityAudit testTheLibraryPassesTheAccessibilityAuditAtTheLargestTextSize`. The summary reports 7 passed.

## Gotchas

- The seed fills only an empty Library. Seeding a Library that has Works adds nothing.
- Covers are VoiceOver-hidden pictures, so XCUITest cannot tell a cover from a placeholder. Prove covers with a screenshot.
- The seeded books have no EPUB, so tapping them opens nothing. An imported book opens its details and then counts as recently opened.
- The grid and list remember their setting per Library: a new `Verify-<run>` starts in the grid.
