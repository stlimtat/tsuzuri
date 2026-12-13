# Concurrent book saves keep a conflict copy

When two devices save the same book before either has synced, both versions are kept. Last-writer-wins by `Work.updatedAt` (ADR 0007) still picks the version that keeps the Work's ID. The other version becomes a new Work, the **conflict copy**, whose name is the EPUB's title plus a localised " (conflict copy)" until that Work is next saved. This amends the consequence in ADR 0008 that a conflict loses one device's unsynced edit: that was acceptable for a metadata edit, but M3 saves can hold an afternoon of content edits. The Lead confirmed the rule on 2026-11-27 (#53).

We rejected merging the two versions (there is no per-entity merge for an EPUB) and asking the user to choose during sync (sync runs when nobody is looking).

## How a concurrent save is recognised
- Every book save records in `Source.derivedFrom` the EPUB file it was built from. Two versions are concurrent when neither was built from the other. A nil `derivedFrom` on either side means unknown history, and plain last-writer-wins applies.
- One link isn't enough when a device saves several times before it syncs, because its own earlier upload can come back to it. So the outbox also remembers every file a waiting save was built from.
- Only a device with a save still waiting to upload makes a copy. It does so when it fetches a record that beats its save, or, when its save wins, just before its upload replaces the record iCloud holds. The second check also catches two uploads that cross, which no fetch sees.

## Consequences
- **The copy has files of its own.** It gets the losing version's EPUB and cover under new file names. #53 first said the copy should name the losing version's files, but the other device doesn't know of the copy yet, and its next save removes those files from iCloud, leaving a copy that never opens. The Lead chose this on 2026-12-13. The cost is that a device whose save wins downloads the other version's files before its upload replaces them.
- **If the other version's files haven't reached iCloud yet, the copy shares them,** both the EPUB and the cover. That happens when a record syncs faster than its EPUB. Waiting instead could hold up this device's uploads for good. Such a copy still can't open if another device saves that book again, or deletes it, before it hears of the copy.
- **If the other version can't be read for another reason,** such as a failed download or a record iCloud won't bring in full, that book's save waits and the sync reports why. Other Works still sync.
- A copy that shares files is stamped 1 ms before the version it keeps, so the same copy made by a third device with files of its own wins over it.
- A replaced file leaves iCloud only once no save or delete is waiting to upload. Until then iCloud's record can still name it.
- A file is therefore removed only when no Work on this device names it, not just when one Work stops naming it.
- Sync clears a losing version's files from iCloud only for books, because every book save writes a new EPUB and cover. A comic's saves share files, so a later save on a device that hasn't synced can still need them.
- **The copy's ID is the UUID of the losing version's EPUB file.** A sync that is retried, or two devices that both notice the same conflict, make the same Work instead of two.
- `RecordSyncBackend.save` must hand over the record it is about to replace, or lose to, before it acts on it. The copy is uploaded at that point, so no device hears of the winner before the copy.
- An extra copy is possible, holding a version its own device has already moved on from: when that device saves again before it hears of the conflict, or when an upload landed but its reply was lost. Keeping one version too many is the safe side to err on.
- Comics keep plain last-writer-wins until per-entity merge lands (ADR 0007).
