# Edit a book's content

On iPad, `Edit Content` opens a book's files: a browser grouped into Reading Order, Styles, Pictures, Fonts and Other, beside the open file and, for markup and styles, a live preview. Files are added, renamed, moved and deleted, each as one undo step. The files share one `Save`, `Undo` and `Redo` with the book's details. A save that a mistake blocks writes nothing and lists what to fix. iPhone doesn't offer `Edit Content`.

## Sub-features

- `content-ipad-only` offers `Edit Content` on iPad, in a book's details and in its Library actions, and never on iPhone.
- `content-files` adds, renames, moves (by drag or **⋯**) and deletes files. A rename updates the links to the file. A delete first says how many links will point to nothing.
- `content-code` shows line numbers and highlighting, and marks the first mistake with `Mistake on line N` once typing pauses.
- `content-keys` takes Command-Z, Shift-Command-Z and Command-S from a hardware keyboard.
- `content-preview` shows typing as it happens. Broken markup keeps the last good page, with `Preview paused: line N`.
- `content-save` writes file edits and metadata edits in one new EPUB, and keeps them across a relaunch.
- `content-blocked-save` lists each problem's file, line and message. Choosing one opens the file at that line, ready to type.
- `content-discard` returns from the files to the details, which ask before unsaved edits are discarded.
- `content-pictures` opens a picture read-only, and says so when a file the package lists isn't in the EPUB.

## How to get to it (user POV)

- Tap a book in the Library, then `Edit Content` in its details.
- Touch and hold a book in the Library, then `Edit Content`.
- Tap **⋯** beside a book in the Library, then `Edit Content`.

## Driving it with verify-tsuzuri

Preconditions:

- An iPad simulator of its own, as the shared one is an iPhone: `VERIFY_SIM_MODE=fresh VERIFY_DEVICE_TYPE="iPad Air 11-inch (M4)" VERIFY_IMPORT=epub3-calibre.epub $V launch`. Import the fixture through [Import EPUBs](./import-epubs.md). `$V library 00-imported` records the files before the edit.

- **Open.** Tap `The Sign of the Four`, then `Edit Content`. The five sections appear, with `chapter.xhtml` in Reading Order. Run `$V screenshot 01-files`.
- **Add and undo.** Tap `Add File`: `untitled.xhtml` appears after the chapter. `Undo` takes it away in one step.
- **Type.** Open `chapter.xhtml` and change a word in a paragraph. The preview shows it, and the file's row is marked as having unsaved changes. Run `$V screenshot 02-typed`.
- **Break it.** Type `<` on its own in the text. `Mistake on line N` appears and the preview says it is paused. Tap `Save`: the sheet lists the file and line. Run `$V screenshot 03-blocked` and `$V library 03-blocked`, whose `files/` match `00-imported`.
- **Go to the line.** Open `style.css`, tap `Save`, then tap the problem. `chapter.xhtml` opens with the cursor on that line. Delete the `<`: the mark goes.
- **Save.** Tap `Save`. The row's mark goes. Run `$V screenshot 04-saved` and `$V library 04-saved`. The record has a later `updatedAt` and a new `sources` ref.
- **The EPUB itself.** Copy `files/source/<new>.epub` out of the run's Library and run `unzip -p <copy> '*chapter.xhtml'`: the changed word is in it.
- **Persist.** `$V relaunch`, open the file again: the word is there, and `Undo` is disabled.
- **Stable-handle check.** Run `$V ui-test testEditContentIsOnlyOnIPad testEditContentFromTheLibraryEditsThatWorkWithItsDetails testFilesAreAddedRenamedMovedAndDeletedEachAsOneUndoStep testAPictureOpensReadOnlyAndAFileTypedInIsMarkedUntilSaved testTypingShowsInThePreviewAndBrokenMarkupPausesIt testTheCodeEditorMarksAMistakeAndTakesTheKeyboardShortcuts testOneSaveWritesAFilesTextAndTheFormsEditWhichSurviveARelaunch testABlockedSaveListsTheMistakeAndChoosingItLandsOnItsLine testLeavingTheFilesWithUnsavedEditsAsksBeforeDiscardingThem testTheFilesPassTheAccessibilityAudit testTheFilesPassTheAccessibilityAuditAtTheLargestTextSize`. The summary reports 11 passed.
- **iPhone.** On an iPhone run, `$V ui-test testEditContentIsOnlyOnIPad` passes.

## Gotchas

- On an iPhone simulator every test above but `testEditContentIsOnlyOnIPad` is skipped, and a skip isn't a pass.
- Tap coordinates in `SKILL.md` are for iPhone 17. Work out the scale from the iPad's own screenshot.
- The first preview of a run waits for WebKit to start and can take most of a minute on a busy Mac.
- In a narrow window or at the largest text sizes, a file opens on a page of its own and `previewSwitch` stands in for the preview beside it.
- The simulator tool can't send a three-finger undo swipe.
- Quick repeated Command-Z drops steps (issue #85).
- Apple Books, a hardware keyboard and two devices saving the same book need real devices. Those are the Lead's manual checks (issue #69).
