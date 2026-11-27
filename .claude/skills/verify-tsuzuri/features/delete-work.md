# Delete a Work

A user can delete a Work from its **⋯** actions button, its context menu or, in the list, its swipe actions. A confirmation, `Delete “<name>”?`, warns that the Work goes from every device and iCloud. Cancel keeps it, and Delete removes the Work from the Library, its record and its files and leaves a tombstone to sync.

## Sub-features

- `delete-confirm` asks `Delete “<name>”?` with the iCloud warning before anything is removed.
- `delete-cancel` keeps the Work when the user cancels or taps outside the popover.
- `delete-remove` removes the Work (the empty state returns when it was the last one), the record and the Page file.
- `delete-tombstone` records the deletion for iCloud (`deletions.json` / outbox tombstone).

## How to get to it (user POV)

- Tap the **⋯** beside a Work and choose `Delete`.
- Long-press a Work and choose `Delete`.
- In the list (View Options → `List`), swipe a Work left and tap the red `Delete`.

## Driving it with verify-tsuzuri

Preconditions:

- Baseline from the README, plus one Work added through [Add a sample Work](./add-sample-work.md) (two if you want to prove both entry points).

- **Ask first.** Tap the **⋯** beside the Work and tap `Delete`. A dialog titled `Delete “Sample Work”?` appears with "This removes the Work and its files from this device, your other devices and iCloud." Run `$V screenshot 08-delete-confirm`.
- **Cancel.** On iOS 26 iPhone the dialog is a popover without a `Cancel` button. Tap well below it (about (200, 780) pt). The dialog closes and the Work stays. `$V library 09-delete-cancelled` still reports `work records: 1`.
- **Delete.** Open the dialog again (this time by long-pressing the Work) and tap its red `Delete`. The Work goes, and `Your Library Is Empty` returns if it was the last Work. Run `$V screenshot 10-deleted` and `$V library 10-deleted`. The dump shows `work records: 0`, no `files/pageImage/<id>.png`, and the deleted Work ID in `deletions.json` or in the outbox `tombstones`.
- **Swipe entry.** Add another Work, switch to the list, swipe its row left and tap `Delete`. The same confirmation appears. Confirm it and check the same end state.
- **Stable-handle check.** Run `$V ui-test testDeletingAsksFirstSayingItLeavesEveryDeviceAndCancelKeepsTheWork`. The summary reports 1 passed. It covers the **⋯** and context-menu entries.

## Gotchas

- Where the popover shows a `Cancel` button (iPad, other iOS versions), use it. Tapping outside is only the iPhone iOS 26 path.
- The swipe action's `Delete` and the dialog's `Delete` share a label. After you swipe, wait for the dialog before tapping `Delete` again.
- A Work whose files were already uploaded could have them evicted rather than present. With iCloud unavailable here, the files are always local.
