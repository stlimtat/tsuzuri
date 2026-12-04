# Rename a Work

A user can rename a Work from its **⋯** actions button, its context menu or, in the list, its swipe actions. The `Rename Work` alert refuses a blank name, trims surrounding spaces, and the new name survives a relaunch. Renaming a book also writes the new name into its EPUB as its title.

## Sub-features

- `rename-blank` keeps `Save` disabled while the name is empty or only spaces.
- `rename-trim` saves `  Night Market  ` as `Night Market`.
- `rename-cancel` leaves the name unchanged.
- `rename-persist` keeps the new name after a relaunch.
- `rename-epub` stores a renamed book's EPUB as a new file with the new title, and removes the old file.

## How to get to it (user POV)

- Tap the **⋯** beside a Work and choose `Rename`.
- Long-press a Work and choose `Rename` from the context menu.
- In the list (View Options → `List`), swipe a Work left and tap `Rename`.

## Driving it with verify-tsuzuri

Preconditions:

- Baseline from the README, plus one Work added through [Add a sample Work](./add-sample-work.md).

- **Actions entry.** Tap the **⋯** beside `Sample Work`. A menu shows `Rename` and `Delete`. Tap `Rename`. The alert `Rename Work` appears with the field prefilled `Sample Work`, plus `Cancel` and `Save`.
- **Blank refused.** Clear the field (`press_key` `select_all`, then `delete`) and type three spaces with `text`. `Save` is greyed out. Run `$V screenshot 05-rename-blank`.
- **Trimmed save.** Clear again, type `  Night Market  ` and tap `Save`. The Work reads `Night Market`, with no leading spaces. Run `$V screenshot 06-renamed` and `$V library 06-renamed`. The record's `"title"` is `"Night Market"` and the record ID is unchanged.
- **Cancel.** Reopen the alert, type `Discard me` and tap `Cancel`. The Work still reads `Night Market`.
- **Context menu entry.** Long-press the Work (`tap` with `duration: 1.2`), tap `Rename` and save `Pressed Name`.
- **Swipe entry.** Switch to the list (View Options → `List`), swipe the row left (from x≈350 to x≈80 at the row's y), tap `Rename` and save `Swiped Name`. The row and the record both read `Swiped Name`.
- **A book.** Launch with `VERIFY_IMPORT=epub3-calibre.epub`, import it and rename it to `Renamed`. Open it: `Title` reads `Renamed`. In `$V library 06-renamed-book`, `sources` names a new file and the old one is gone.
- **Persist.** Run `$V relaunch`, then `$V screenshot 07-rename-relaunch`. The Work reads `Swiped Name`, still in the list.
- **Stable-handle check.** Run `$V ui-test testRenamingFromTheVisibleActionsRefusesABlankNameAndSavesTheTrimmedOne testARenamedWorkSurvivesARelaunch`. The summary reports 2 passed. They cover the **⋯** and context-menu entries. `testRenamingABookInTheLibraryChangesItsTitle` covers a book.

## Gotchas

- The XCUITest flows do not swipe. The swipe entry is proven only by driving it with the tool.
- The rename is checked on the Work's rendered name and the record's title, not on the text typed into the field.
- Typing into the alert needs the simulator's software or hardware keyboard to take focus. If the `text` action types nothing, tap the field first.
