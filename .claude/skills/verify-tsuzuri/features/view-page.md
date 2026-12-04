# View a comic's Page

Tapping a comic Work opens a sheet showing its first Page image. `Done` closes it and returns to the Library, where the Work now counts as recently opened. A book opens its [details](./edit-book-metadata.md) instead.

## Sub-features

- `view-open` opens the sheet with the Page image (`pageImage`) at a non-zero size.
- `view-done` closes the sheet with `Done` and leaves the Work in place.
- `view-recent` puts the Work first under View Options → `Recently Opened`, without changing its record.

## How to get to it (user POV)

- Tap a comic Work in the Library, in the grid or the list.

## Driving it with verify-tsuzuri

Preconditions:

- Baseline from the README, plus one Work added through [Add a sample Work](./add-sample-work.md).

- **Open.** Tap the `Sample Work` picture or name. A sheet slides up showing the golden Page `p01-vertical-grid` (a manga page with vertical text), with `Done` at the top right. Run `$V screenshot 03-page-sheet`.
- **Close.** Tap `Done`. The sheet goes away and `Sample Work` is still listed. Run `$V screenshot 04-after-done`.
- **No side effect.** Run `$V library 04-after-done`. The record is unchanged from before the tap (same `updatedAt`): when a Work was opened is kept on this device only.
- **Stable-handle check.** Run `$V ui-test testTappingAComicShowsItsPageUntilDone testSortingByNameRecentlyAddedAndRecentlyOpened`. The summary reports 2 passed.

## Gotchas

- A long press opens the context menu instead of the sheet. Keep taps short.
- Tapping the **⋯** beside the name opens the actions menu, not the Page.
- Swiping the sheet down also closes it. That path is not mapped as a separate entry point yet.
