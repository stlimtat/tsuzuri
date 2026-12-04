# Edit a book's metadata

Tapping a book opens its details: a form for the cover, title, sort title, authors, series and number, ISBN, publisher, date, languages, description, subjects and contributors. Nothing is written until `Save`, which stores a new EPUB and cover, updates the Work and removes the files they replace. `Undo` and `Redo` step through the edits while the book is open. Leaving with unsaved edits asks first.

## Sub-features

- `edit-save` writes the edits into a new EPUB, shows them in the Library, and keeps them across a relaunch.
- `edit-record` gives the Work record the EPUB's title, authors, series and language, with new `sources` and `cover` files. The old files are gone from `files/` and queued as `removals` in the outbox.
- `edit-undo` undoes and redoes one step per field typed in or button tapped, also across a `Save`. The steps are gone once the book is closed.
- `edit-discard` asks `Discard your unsaved changes?` when leaving with unsaved edits, and doesn't ask without them. Swiping back is off while there are unsaved edits.
- `edit-title` keeps `Save` disabled while the title is blank, with `This field can’t be blank.`
- `edit-number` keeps `Save` disabled while the series number isn't one, with `This isn’t a number. Enter one such as 2 or 2.5.`
- `edit-language` keeps `Save` disabled once the last language is removed, with `Add at least one language.`
- `edit-isbn` shows `Valid ISBN` or `This isn’t a valid ISBN. Check each digit.` as the ISBN is typed. A wrong one keeps `Save` disabled.
- `edit-unique` explains why an ISBN that the EPUB uses as its unique identifier can be changed but not removed.
- `edit-lists` adds, removes and reorders authors, languages, subjects and contributors from each entry's **⋯**.
- `edit-cover` replaces the cover from Photos or Files.

## How to get to it (user POV)

- Tap a book in the Library, in the grid or the list.

## Driving it with verify-tsuzuri

Preconditions:

- Baseline from the README, launched with `VERIFY_IMPORT=epub3-calibre.epub $V launch`, and the fixture imported through [Import EPUBs](./import-epubs.md). `$V library 00-imported` records the files before the edit.

- **Open.** Tap `The Sign of the Four`. The form opens with the green cover, `Save`, `Undo` and `Redo` disabled. Run `$V screenshot 01-details`.
- **Edit.** Change `Title` to `The Sign of Four`. Tap `Add Author` and type a second author. `Save` and `Undo` turn on. Run `$V screenshot 02-edited`.
- **Undo and redo.** Tap `Undo`: the last step goes. Tap `Redo`: it comes back.
- **Discard prompt.** Tap the back arrow. The alert appears. `Keep Editing` returns to the form with the edits.
- **Save.** Tap `Save`. It turns off again, and so does the prompt: the back arrow goes straight to the Library, which shows the new title and authors. Run `$V screenshot 03-saved` and `$V library 03-saved`. The record has the new `"title"` and `"authors"`, a later `updatedAt`, and `sources` and `cover` refs that differ from `00-imported`. The old files are gone from `files/`, and `outbox.json` lists them under `removals`.
- **The EPUB itself.** Copy `files/source/<new>.epub` out of the run's Library and run `unzip -p <copy> '*.opf'`: the title and creators are the edited ones.
- **Persist.** `$V relaunch`, open the book: the edits are there, and `Undo` is disabled.
- **Stable-handle check.** Run `$V ui-test testEditingABooksTitleAndAuthorsPersistsAcrossARelaunch testUndoAndRedoStepThroughABooksEdits testLeavingWithUnsavedEditsAsksBeforeDiscardingThem testABookNeedsATitleAndAValidISBNToSave testAuthorsCanBeReorderedAndRemoved testEveryOtherFieldCanBeEditedAndSaved testEveryTextFieldIsLabelled testASeriesNumberThatIsNotOneBlocksSave testABookKeepsALanguage testChoosingACoverFromPhotosReplacesIt testRenamingABookInTheLibraryChangesItsTitle testTheMetadataEditorPassesTheAccessibilityAudit testTheMetadataEditorPassesTheAccessibilityAuditAtTheLargestTextSize`. The summary reports 13 passed.

## Gotchas

- The seeded books (`VERIFY_SEED=1`) have no EPUB, so tapping them opens nothing. Import a fixture.
- `Title` is the label of a metadata field. Elsewhere the UI still calls a Work by its name (`CONTEXT.md`, Book metadata).
- A typed step is one undo step until the field loses focus.
- The Files picker shows only the simulator's own Files, so put a picture in its `On My iPhone` folder (`On My iPad` on iPad) before choosing a cover from Files.
- Another device changing or deleting the open book needs two signed-in devices (`docs/release/testflight-checklist.md`). `scripts/test.sh App` covers the logic.
