# Library launch and status

Opening Tsuzuri shows the Library: the Works the user has imported, books and comics together, or with none a "Your Library Is Empty" state that offers to import EPUBs. One sync indicator at the bottom says whether the Library is up to date with iCloud and how much space it takes on this device; tapping it explains the status. The ⓘ button opens About Tsuzuri with the build and commit and the third-party acknowledgements.

## Sub-features

- `launch-empty` shows "Your Library Is Empty" with an `Import EPUBs` button and no Works. The button opens the Files picker for EPUBs (see [Import EPUBs](./import-epubs.md)).
- `launch-sync` shows the indicator `Offline · <size> on this device`; tapping it opens a sheet saying iCloud is unavailable and changes are kept on this device.
- `launch-build-info` shows `Build <number> · <short commit>` in About Tsuzuri, where the commit is the installed build's commit (or `dev` when none was stamped).
- `launch-acknowledgements` shows the bundled `THIRD_PARTY_LICENSES` text from About Tsuzuri → Acknowledgements.

## How to get to it (user POV)

- Launch the app from the home screen.
- Bring it back to the foreground after leaving it (this triggers a sync request and a list refresh).
- Tap the indicator at the bottom; tap ⓘ at the top left.

## Driving it with verify-tsuzuri

Preconditions:

- Baseline from the README. `$V launch` has just run.

- **Empty state.** Take a tool `screenshot`. The title reads `Library`, the centre reads `Your Library Is Empty` / "Import EPUBs from Files to add them to your Library." with an `Import EPUBs` button, and there is no Work. `$V library 00-empty` reports `work records: 0`.
- **Import entry.** Without `VERIFY_IMPORT`, tap `Import EPUBs`. The Files picker opens. Tap `Cancel`; the empty Library is back.
- **Sync indicator.** The bottom reads `Offline · 0 bytes on this device` (more once Works exist). Tap it: a sheet titled `iCloud` reads "iCloud is unavailable. Your changes are kept on this device and sync when iCloud is back." and shows the storage. Tap `Done`.
- **About.** Tap ⓘ. The sheet reads `Build 1 · <first 7 characters of git rev-parse HEAD>`; `$V doctor` reports the same commit on its `build:` line. Tap `Acknowledgements`: the text starts "Third-party software in Tsuzuri".
- **Foreground.** Use the tool's `button` `HOME`, then `$V relaunch` (or tap the app icon). The Library reappears unchanged.
- **Stable-handle check.** Run `$V ui-test testAnEmptyLibraryOffersImportFromFilesAndAboutShowsTheBuildAndAcknowledgements testTheOneSyncIndicatorShowsOfflineWithStorageAndExplainsIt`. The summary reports 2 passed.

## Gotchas

- `Offline` is the only status this harness can produce. Do not claim `Synced` behavior from it.
- A locally built app shows the commit `$V build` stamped. A build made without `TSUZURI_COMMIT` (Xcode Run, `scripts/build-app.sh` alone) shows `dev`.
- The first launch on a fresh simulator can take minutes. If `launch` times out, `doctor` usually shows the app up.
