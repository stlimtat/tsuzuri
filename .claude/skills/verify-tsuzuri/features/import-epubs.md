# Import EPUBs

A user imports EPUBs into the Library from the Files picker, from another app's share sheet or "Open in", or on iPad by dragging them onto the Library. Each EPUB becomes a new book Work named after the EPUB's own title, with its authors and its cover, even when the same file was imported before. A sheet lists every chosen file with its own status and an overall count. DRM-protected, damaged and unsupported files are refused with a plain explanation, add nothing, and the rest of the import carries on. The sheet can be hidden while files remain; a bar at the bottom of the Library then shows the count and brings the sheet back.

## Sub-features

- `import-book` adds a Work named by the EPUB's title, with its authors in the label and its cover as the picture.
- `import-record` writes a book Work record (`"kind":"book"`, `book.authors`, `book.cover`, one Source) with the EPUB in `files/source/` and a JPEG cover in `files/cover/`, both queued in the outbox.
- `import-status` lists each file as `Waiting`, `Importing…`, `Added to your Library as “<name>”` or its refusal, under a summary that reads `Importing <n> of <total>` and then `Import Finished` with `<n> imported` and, when any was refused, `<n> couldn’t be imported`.
- `import-drm` refuses a DRM-protected EPUB: `This EPUB is copy-protected (DRM), so Tsuzuri can’t open it. Import a DRM-free copy instead, …`.
- `import-damaged` refuses a damaged or hostile file: `This file is damaged or isn’t an EPUB, so Tsuzuri can’t open it. Try downloading it again.` The app keeps running.
- `import-twice` makes a second Work, with its own files, for a file imported before.
- `import-hide` hides the sheet with `Hide` while files remain; the bar `importStatus` follows the import and reopens the sheet. `Done` closes a finished import and clears its status.
- `import-persist` keeps the imported books after a relaunch.

## How to get to it (user POV)

- Tap `Import EPUBs` in the empty Library, or `+` at the top right (in Debug builds, `+` → `Import EPUBs`). The Files picker opens for EPUBs, several at a time.
- In Files or another app, share an EPUB to Tsuzuri, or use "Open in". The app opens and imports it.
- On iPad, drag EPUBs from Files onto the Library.

## Driving it with verify-tsuzuri

Preconditions:

- Baseline from the README, launched with fixture EPUBs: `VERIFY_IMPORT=epub3-calibre.epub,drm-rights.epub,bad-corrupt-package.epub $V launch`. The bundled fixtures are `epub3-calibre.epub` (The Sign of the Four, green cover), `epub2-reflowable.epub` (A Study in Scarlet, red cover), `drm-rights.epub` and `bad-corrupt-package.epub`. With `VERIFY_IMPORT` set, Import EPUBs imports those files instead of opening the Files picker; without it, it opens the picker.

- **Before.** `$V screenshot 00-empty`: `Your Library Is Empty`.
- **Import.** Tap `Import EPUBs`. The sheet `Import EPUBs` lists the three files. Once it reads `Import Finished`, `1 imported`, `2 couldn’t be imported`, run `$V screenshot 01-import-status`. Drag the sheet up (or scroll) to show each refusal's explanation and take `02-refusals`.
- **Result.** Tap `Done`. The Library shows `The Sign of the Four` by `Arthur Conan Doyle` with the green cover. `$V screenshot 03-imported` and `$V library 03-imported`: one record with `"kind":"book"`, `"title":"The Sign of the Four"`, a `cover/…jpg` and a `source/…epub` in `files/`, both in `outbox.json`.
- **Twice.** Relaunch with only the good fixture (`VERIFY_IMPORT=epub3-calibre.epub $V relaunch`) and import again. Two Works named `The Sign of the Four`, two records with different IDs and different files.
- **Persist.** `$V relaunch`: the books are still there with their covers.
- **Stable-handle check.** `$V ui-test testImportingAnEPUBShowsTheBookWithItsCover testADRMProtectedEPUBIsRefusedWithTheExplanation testADamagedFileIsRefusedWithoutACrash testImportingTwoEPUBsShowsEachOnesProgressAndAddsBoth testImportingTheSameEPUBTwiceGivesTwoWorks testAHiddenImportKeepsGoingAndItsStatusBarBringsItBack testTheImportStatusPassesTheAccessibilityAuditAtTheLargestTextSize`. The summary reports 7 passed.

## Gotchas

- `VERIFY_IMPORT` applies at launch: change it with `relaunch` or `reinstall`. A relaunch without it brings the Files picker back.
- The fixtures import in well under a second, so `Importing <n> of <total>` and `Hide` flash by. To see them, import one fixture many times (`VERIFY_IMPORT` repeating a name 40 times), as `testAHiddenImportKeepsGoingAndItsStatusBarBringsItBack` does.
- The Files picker, "Open in" and drag and drop from another app can't be driven here: the picker shows only the simulator's own Files, and XCUITest can't drag from another app. They share the import path the fixtures take. Report them as **not driven** unless you put EPUBs in the simulator's Files and pick them by hand.
- Fixture EPUBs are bundled in Debug builds only; a Release build has none and always opens the picker.
