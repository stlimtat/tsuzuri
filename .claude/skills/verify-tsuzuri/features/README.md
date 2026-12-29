# Tsuzuri verification map

This directory is the maintained source for verifying Tsuzuri's user-facing behavior. Read this index before driving the app, then use the matching feature file as the recipe. The app today is the Library screen with EPUB import, a book's details with its metadata editor, and on iPad the content editor. The Player and the EPUB reader join it later. Add a file here for each one as it ships.

## Baseline preconditions

- `V=.claude/skills/verify-tsuzuri/scripts/verify-tsuzuri`
- `$V build` then `$V launch`. You get the erased simulator `tsuzuri-verify` (or `tsuzuri-verify-<run>` with `VERIFY_SIM_MODE=fresh`) with the app open on an empty Library `Verify-<run>` and iCloud unavailable.
- `$V doctor` prints `doctor: healthy`.
- `$V env` gives the `UDID` to pass as `device` on every iOS Simulator tool call.
- Never drive a simulator that this run did not launch (check `$V env`).

## Driving conventions

- Start every recipe from the baseline. The Library starts empty unless you launch with `VERIFY_SEED=1`, which starts it with three books and the sample comic.
- User path: the iOS Simulator tool (`screenshot`, `tap`, `text`, `swipe`), with coordinates read off a fresh screenshot. Do not reuse coordinates across layouts.
- Stable-handle path: `$V ui-test <method>` runs the matching `LibraryFlowTests` method. Afterward `doctor` reports `STALE`: run `$V reinstall` before driving by hand again.
- Mutations can take a second or two to show, most of all on an Intel Mac. Take the after screenshot only once the screen has changed. The tool's tap result says whether it did.
- The UI uses the domain words from `CONTEXT.md`: Library, Work, Page. A Work is called by its name in the UI, never its title, which is a glossary _Avoid_ word. `Title`, `Sort Title`, `Series` and `Role` appear only as the labels of a book's metadata fields.

## Proof and skip reporting

- UI proof is a before and an after screenshot (`$V screenshot NN-step`), with the sync indicator visible. The build and commit are in About Tsuzuri (ⓘ).
- Mutation proof adds `$V library NN-step`: the Work record in `works/`, the Page file in `files/`, and the `outbox.json` / `deletions.json` entry.
- Persistence proof is `$V relaunch`, then a screenshot and a Library dump.
- Record the feature ID and the entry point with every artifact.
- Report an entry point you could not reach with the attempted step and the unmet precondition. Never report it as verified through a different entry point.

## Feature entry contract

Each feature file starts with an H1 and one paragraph on the user-visible behavior, then exactly four H2s in this order: `Sub-features`, `How to get to it (user POV)`, `Driving it with verify-tsuzuri`, `Gotchas`. Keep implementation details out. Name only user paths, stable handles, required state, commands and observable proof.

## Features

- [Library launch and status](./library-launch.md) covers the empty state, the sync indicator, About Tsuzuri and the acknowledgements.
- [Browse the Library](./browse-library.md) covers books with and without covers, grid and list, sort, search and the kind filter.
- [Import EPUBs](./import-epubs.md) covers the import entry points, each file's status and the overall count, DRM and damaged-file refusals, importing a file twice and hiding a running import.
- [Add a sample Work](./add-sample-work.md) covers the toolbar add menu, the new Work, the record on disk and persistence across relaunch.
- [View a comic's Page](./view-page.md) covers tapping a comic, the Page sheet, closing it with Done and recently opened.
- [Edit a book's metadata](./edit-book-metadata.md) covers a book's details: every field, undo and redo, Save, the discard prompt, the title and ISBN checks and the cover.
- [Edit a book's content](./edit-book-content.md) covers the iPad's file browser, code editor and preview, one Save with the metadata, and a blocked save leading to its line.
- [Rename a Work](./rename-work.md) covers the **⋯**, context menu and swipe entry points, blank-name refusal, trimming, cancel and persistence.
- [Delete a Work](./delete-work.md) covers the **⋯**, context menu and swipe entry points, the confirmation, cancel and the tombstone.

## Not drivable here

- Live iCloud sync (`Synced`, `Syncing`, `iCloud full`, remote Works arriving on pull to refresh) needs a signed build with an iCloud account. See `docs/release/testflight-checklist.md`.
- The "Something went wrong" alert has no user path that reliably triggers it.
