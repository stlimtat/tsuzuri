# Add a sample Work

In Debug builds the toolbar `+` menu's **Add Sample Work** adds a one-Page comic Work named "Sample Work" to the Library. It appears with its first Page as its picture and `1 Page`, is saved on the device, is queued for iCloud, and survives a relaunch.

## Sub-features

- `add-row` adds one Work reading `Sample Work`, `1 Page`, with the Page as its picture, and hides the empty state.
- `add-record` writes one Work record and its Page image, and queues both in the outbox.
- `add-persist` keeps the Work after the app is relaunched.
- `add-offline` works while iCloud is unavailable (the indicator stays `Offline`).

## How to get to it (user POV)

- Tap `+` at the top right of the Library, then `Add Sample Work`. Release builds have no Add Sample Work; their `+` is Import EPUBs.

## Driving it with verify-tsuzuri

Preconditions:

- Baseline from the README. The Library is empty (`$V library 00-empty` reports `work records: 0`).

- **Before.** Run `$V screenshot 00-before-add`. It shows `Your Library Is Empty`.
- **Add.** Tap `+` (read it off a fresh screenshot), then `Add Sample Work` in the menu. Take screenshots until the Work appears (1 to 3 s). It reads `Sample Work` / `1 Page` under the Page picture, and the indicator still reads `Offline`.
- **After.** Run `$V screenshot 01-after-add`.
- **Side effect.** Run `$V library 01-after-add`. It shows `work records: 1`, and the record has `"title":"Sample Work"`, `"kind":"comic"` and one chapter with one page whose `sourceEntry` is `p01-vertical-grid.png`. `files/pageImage/<id>.png` exists, and `outbox.json` lists the Work ID and that file.
- **Persist.** Run `$V relaunch`, then `$V screenshot 02-after-relaunch` and `$V library 02-after-relaunch`. You see the same single Work and the same record ID.
- **Stable-handle check.** Run `$V ui-test testAddingASampleWorkShowsItWithOnePage testTheOneSyncIndicatorShowsOfflineWithStorageAndExplainsIt`. The summary reports 2 passed.

## Gotchas

- The Work can take a second or two to appear, most of all on an Intel Mac. A screenshot right after the tap still shows the empty state. Wait for the change before you call it failed.
- Every tap adds another Work with the same name. Count records in the dump, not names on screen.
- The `ui-test` methods use their own Libraries, so their Works never show in `Verify-<run>`.
