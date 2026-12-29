---
name: verify-tsuzuri
description: Build, launch and drive the Tsuzuri iOS app in its own throwaway iOS Simulator, the way a user does, and capture proof (screenshots, the on-disk Library, XCUITest results) that a change works. Use before calling any app-facing change done, when asked to verify, QA, smoke-test or "prove it works" in Tsuzuri, or when a pstack playbook asks for verification on the real surface.
---

# Verify Tsuzuri

Tsuzuri's user surface is an iPhone and iPad app (`Apps/iOS`, scheme `Tsuzuri`, bundle `net.stlim.tsuzuri`). Today the app is the **Library** (`Apps/iOS/Tsuzuri/LibraryView.swift`): books and comics as a grid or a list, with sort, search, a kind filter, EPUB import, view a comic's Page, rename, delete, one sync indicator and an About sheet. Tapping a book opens its **details** (`Apps/iOS/Tsuzuri/BookDetailView.swift`), the metadata editor, and on iPad **Edit Content** opens its files (`Apps/iOS/Tsuzuri/BookContentView.swift`), the content editor. The EPUB reader (milestone M4) and the macOS target are not in the app yet. Add their features to [`features/`](features/README.md) when they land.

Everything goes through one helper. Run it from anywhere in the checkout:

```bash
V=.claude/skills/verify-tsuzuri/scripts/verify-tsuzuri
$V            # prints the command list
```

Run state and evidence live in `<repo>/.verify/<run>/` (gitignored). `.verify/latest` points at the newest run. Set `VERIFY_RUN=<run>` to address an older one.

## Launch

1. `$V build` builds `Tsuzuri.app` (Debug, iOS Simulator, unsigned) through `scripts/build-app.sh`, stamped with `git rev-parse HEAD` (with `-dirty` when tracked files have changes). A warm build takes about 30 s. A cold one can take several minutes, most of all on an Intel Mac, so run it in the background.
2. `$V launch` **erases and boots the simulator `tsuzuri-verify`** (an iPhone 17 on the newest installed iOS runtime, created on first use), installs the build and launches it with `-TsuzuriUITesting` and `TSUZURI_UI_TEST_LIBRARY=Verify-<run>`. That debug-only switch (`Apps/iOS/LibraryDebug/LibraryLaunch.swift`) opens an **empty Library in the app's tmp directory with iCloud unavailable**, so the run never touches a real Library or iCloud account. Launch can take a minute or more (about 1.5 on an Intel Mac). If `tsuzuri-verify` is already booted, `launch` refuses: another run owns it. Clean that run up, or set `VERIFY_SIM_MODE=fresh`, which creates a throwaway `tsuzuri-verify-<run>` simulator that cleanup deletes.
3. Ready means the app process is running and has created `works/` in its Library. `launch` waits up to 120 s for that, then prints `run=… udid=… library=… artifacts=…` and saves `00-launched.png`. If it times out, run `$V doctor`. The app is often up and only slow.

A journey starts from an empty Library and makes its own Works with **+** → **Add Sample Work** (a one-Page comic, `p01-vertical-grid.png` from the golden set). Books come from EPUB import: `VERIFY_IMPORT=epub3-calibre.epub,drm-rights.epub $V launch` makes Import EPUBs import those fixture EPUBs (bundled from `Fixtures/epub` in Debug builds) instead of opening the Files picker, which only the simulator's own Files can feed (see [Import EPUBs](features/import-epubs.md)). Or seed them: `VERIFY_SEED=1 $V launch` starts the Library with Rashōmon (a book without a cover), Sample Work, Kokoro and Night on the Galactic Railroad (books with covers), in that order of adding (`Apps/iOS/LibraryDebug/LibrarySeed.swift`).

## Doctor

`$V doctor` is read-only. It checks four things: this run's simulator (by UDID and name) is booted; the installed app's `TsuzuriCommit` matches the checkout's HEAD; the app process is running; and the run's Library exists on disk. It exits non-zero and names the failing line when the instance is not worth driving. Run it first, and again whenever anything looks off.

- `build: STALE`: you changed code, or `ui-test` reinstalled its own build. Run `$V build` (if you changed code), then `$V reinstall`. The reinstall keeps the app's data, so the run's Library and its Works survive.
- `app: NOT RUNNING`: run `$V relaunch`. It reopens the same Library.

## Drive

There are two harnesses. Use both for a proof: the tool for the path a user takes, XCUITest for stable-handle assertions.

**1. The Claude Code iOS Simulator tool (`mcp__Claude_Code_iOS_Simulator__control`) is the user's path.** Get the UDID from `$V env`, then pass `device: <UDID>` on every call so you never drive another simulator. Call `attach` once to open the live panel. The first use of a device asks the user for access. The shared `tsuzuri-verify` simulator keeps its UDID across runs, so the user grants access once. A `fresh` simulator asks again every run. If the user does not answer (they are away), the tool path is blocked: drive with `ui-test`, and report the tool's entry points as **not driven** with that reason. Then loop: `screenshot`, tap, `screenshot`. Coordinates are in device points (402×874 on iPhone 17). Read them off a fresh screenshot: the image is scaled, so multiply image pixels by 402 / image width. Long-press is `tap` with `duration: 1.2`. Type with `text`. Swipe a row left with `swipe` from x≈350 to x≈80 at the row's y.

**2. XCUITest (`$V ui-test [testMethod...]`) uses stable handles.** It runs `Apps/iOS/TsuzuriUITests/LibraryFlowTests.swift` on this run's simulator, either all of it or only the named methods. The result bundle and a JSON summary go in the artifacts folder. Each test launches its own empty Library, so these tests do not see Works you added by hand. The run reinstalls the app from the test build, so `doctor` reports `STALE` afterward. To check new behavior, add a test method there and run it by name.

Stable handles (accessibility identifiers and labels in `LibraryView.swift`):

| Handle | What it is |
| --- | --- |
| `addWork` | The toolbar `+` (top right). In Debug builds a menu holding `importEPUBs` ("Import EPUBs") and `addSampleWork` ("Add Sample Work") |
| `viewOptions` | The toolbar filter button: `Grid` / `List`, sort by `Name` / `Recently Added` / `Recently Opened`, show `All Works` / `Books` / `Comics` |
| `about` | The toolbar ⓘ (top left), opening About Tsuzuri with `buildInfo` (`Build <number> · <short commit>`) and `acknowledgements`, which shows `acknowledgementsText` |
| `workRow` | One Work, in the grid or the list. Its label is the name, then the authors (books) or `N Pages` (comics). Tapping a comic opens its Page and a book its details. A seeded book has no EPUB and opens nothing |
| `workActions` | The **⋯** beside each Work, labelled `Actions for “<name>”`: `Rename`, `Delete`. The same actions are in the context menu and, in the list, the swipe actions |
| `emptyLibrary`, `emptyLibraryImport` | The "Your Library Is Empty" state and its Import EPUBs button |
| `importSummary`, `fileImport`, `closeImport` | In the `Import EPUBs` sheet: the overall count (`Importing <n> of <total>`, then `Import Finished`, `<n> imported`, `<n> couldn’t be imported`), one row per chosen file (its name, then its status or refusal), and the toolbar button (`Hide` while files remain, then `Done`) |
| `importStatus` | The bar above the sync indicator while a hidden import has a status to show; it reopens the sheet |
| `noResults` | The state shown when a search or the kind filter matches nothing |
| `saveMetadata`, `undoEdit`, `redoEdit`, `backToLibrary` | In a book's details: the toolbar. `backToLibrary` replaces the system's back button (labelled `Library` too) while there are unsaved edits, and opens the `Discard your unsaved changes?` alert with `Discard Changes` and `Keep Editing` |
| `titleField`, `sortTitleField`, `seriesField`, `seriesNumberField`, `isbnField`, `publisherField`, `dateField`, `descriptionField` | The form's single fields. `titleProblem`, `isbnCheck` and `refusal` say what is wrong or right under them |
| `authorNameField`, `authorSortNameField`, `contributorNameField`, `contributorSortNameField`, `rolePicker`, `subjectField`, `languageField` | One per entry of a list. `addAuthor`, `addContributor`, `addSubject` and `addLanguage` add one. `authorActions`, `contributorActions`, `subjectActions` and `languageActions` are each entry's **⋯**: `Move Up`, `Move Down`, `Remove` |
| `cover`, `coverFromPhotos`, `coverFromFiles` | The cover and where to choose another |
| `editContent` | In a book's details, on iPad only: opens its files. `Edit Content` is in the Work's actions too |
| `file-<name>`, `fileActions-<name>`, `addFile`, `fileNameField` | In the files: one file's row (its value is `Unsaved changes` until saved), its **⋯** (`Add File After`, `Rename`, `Move Up`, `Move Down`, `Delete`), the add button and the rename field |
| `fileText`, `markupProblem`, `filePicture`, `fileMissing` | The open file: its text, the `Mistake on line N` note, a picture, or the state for a file the EPUB lacks |
| `filePreview`, `previewPaused`, `previewUnused`, `previewSwitch` | The preview, its notes, and the `Text` / `Preview` switch where there is no room for both |
| `saveProblem`, `saveProblemsHeader` | In the sheet a blocked save opens: one row per problem, and its header |
| `pageImage` | The Page image in the sheet that opens when you tap a comic. Close it with the `Done` button |
| `Rename Work` alert, `renameField`, `Save`, `Cancel` | The rename flow |
| `Delete “<name>”?` dialog, `Delete`, `Cancel` | The delete confirmation |
| `syncStatus`, `syncDetails` | The one sync indicator at the bottom, labelled `iCloud: <status> · <size> on this device`, and the sheet it opens explaining the status |

**Read the side effect.** `$V library <name>` dumps the run's Library to `<artifacts>/<name>.txt`: each Work's JSON record in `works/`, the Page files in `files/`, and `outbox.json` / `deletions.json`, which are what would sync to iCloud. Every mutation journey checks this dump, not only the screen.

**Check persistence.** `$V relaunch` terminates the app and relaunches it on the same Library.

## Evidence

Evidence goes to `.verify/<run>/artifacts/`. Name files `NN-<step>.png` / `.txt` in journey order.

- `$V screenshot <name>` saves a full-resolution PNG from `simctl`. Take one before and one after every action that you claim works. The tool's own screenshots are for steering and are not saved to the artifacts folder.
- `$V library <name>` saves the on-disk state that proves the mutation (record written, renamed or removed, file present, outbox entry, tombstone).
- `$V ui-test` saves `ui-test-<time>.xcresult` with `-summary.json` / `-tests.json`. Open the bundle with `open <path>` to see failure screenshots.

Proof standards:

- Drive the real user path: taps, menus and alerts. `-TsuzuriUITesting` is allowed because it only swaps the iCloud backends for an unavailable one. That is a production boundary: the same code path runs when a user is signed out of iCloud.
- Capture the action and the resulting state, and show the Library dump alongside the screen.
- The sync indicator reading `Offline` is expected in every run. An unsigned simulator build cannot reach iCloud. Never report sync as verified from this skill.
- Report each journey as **verified**, **failed** (with the step and what you observed) or **not driven** (with why). Do not report a journey as verified through a different entry point than the one named.

## Cleanup

`$V cleanup` terminates the app and shuts down **only this run's simulator** (by UDID). The shared `tsuzuri-verify` simulator is kept and erased at the next launch. A `fresh` one is deleted, but only if it still carries its `tsuzuri-verify-<run>` name. Cleanup then lists the kept evidence. It never touches other simulators, never kills processes by name and never deletes `.verify/`. Run it after every run, failed ones too. Remove old evidence yourself with `rm -rf .verify/<run>` when you no longer need it.

## Isolation and limits

- One run at a time uses the shared simulator. For runs side by side, give each `VERIFY_SIM_MODE=fresh`. Do not run two `ui-test`s at once: they share the derived data at `$TMPDIR/tsuzuri-ui-test/derived`. Never point the helper or the tool at the user's own simulators (`iPhone 17` etc.). `scripts/ui-test.sh` uses those, and the helper does not.
- These cannot be driven here: live iCloud sync between devices, the `iCloud full` banner, `Synced` / `Syncing` status and pull-to-refresh bringing in remote Works. They need a signed build and an iCloud account (`docs/release/testflight-checklist.md`). The logic for them is covered by `scripts/test.sh Persistence` and `scripts/test.sh App`, which are tests, not verification.
- `build` covers both simulator architectures, arm64 and x86_64. `ui-test` builds only for this Mac's own (`uname -m`).

## Feature map

[`features/README.md`](features/README.md) is the maintained list of user-facing journeys and how to prove each one. A proof of a change covers every entry point the map lists for the features the change touches. Keep the map current with `/pstack:maintain-verification-skill`.
