# Concurrent book saves keep a conflict copy

When two devices save the same book before either has synced, both versions are kept. Last-writer-wins by `Work.updatedAt` (ADR 0007) still picks the version that keeps the Work's ID. The other version becomes a new Work, the **conflict copy**, whose name is the EPUB's title plus a localised " (conflict copy)" until that Work is next saved. This amends the consequence in ADR 0008 that a conflict loses one device's unsynced edit: that was acceptable for a metadata edit, but M3 saves can hold an afternoon of content edits. The Lead confirmed the rule on 2026-11-27 (#53).

We rejected merging the two versions (there is no per-entity merge for an EPUB) and asking the user to choose during sync (sync runs when nobody is looking).

## How a concurrent save is recognised
- Every book save records in `Source.derivedFrom` the EPUB file it was built from. Two versions are concurrent when neither was built from the other. A nil `derivedFrom` on either side means unknown history, and plain last-writer-wins applies.
- One link isn't enough when a device saves several times before it syncs, because its own earlier upload can come back to it. So the outbox also remembers every file a waiting save was built from.
- Only a device with a save still waiting to upload makes a copy. It does so when it fetches a record that beats its save, or, when its save wins, just before its upload replaces the record iCloud holds. The second check also catches two uploads that cross, which no fetch sees.

## Consequences
- **The copy's ID is the UUID of its EPUB file.** A sync that is retried, or two devices that both notice the same conflict, make the same Work instead of two.
- The copy names the losing version's files; nothing is duplicated. A file is therefore removed only when no Work names it, not just when one Work stops naming it.
- `RecordSyncBackend.save` must hand over the record it is about to replace, or lose to, before it acts on it.
- An extra copy is possible when history is unknown to the device, such as after an upload that landed but whose reply was lost, followed by two saves elsewhere. Keeping one version too many is the safe side to err on.
- Comics keep plain last-writer-wins until per-entity merge lands (ADR 0007).
