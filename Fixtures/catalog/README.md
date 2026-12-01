# Catalog fixtures

Responses from the two catalogs `BookLookup` reads, served to its tests by a fake transport so no test touches the
network. Each catalog's JSON is an external contract that `BookLookup`'s parsers are checked against. When a
catalog changes its JSON, re-record with `bash Fixtures/catalog/record.sh` and update the tests that read the
changed files.

Recorded files are real responses, saved byte for byte on 2026-11-30 by `record.sh`, which sends the same queries
`BookLookup` sends. Constructed files are written by hand, for answers the catalogs can't be made to give on demand.
HTTP 429 and 5xx answers need no file, because the parsers decide on the status alone; the tests serve those statuses
with an empty body.

The Internet Archive asserts no rights over Open Library's catalog data, and openBD offers its bibliographic data for
free use. The Lead confirms both catalogs' terms before the release that ships lookups (ADR 0009). The books are
chosen to be public-domain works where the catalog's record allows it.

| File | Exercises | Source |
|---|---|---|
| `openlibrary-isbn-hit.json` | ISBN lookup hit: a work with 95 subjects, its matching edition with cover, publisher, date and language | Recorded: ISBN 9780141439518, Austen, Pride and Prejudice (Penguin, 2003) |
| `openlibrary-work.json` | The work record an ISBN hit's description comes from, with the description as a `/type/text` object holding two paragraphs | Recorded: work OL66554W, the work of `openlibrary-isbn-hit.json` |
| `openlibrary-isbn-japanese-hit.json` | A Japanese ISBN Open Library knows, for the fallback from openBD; no cover | Recorded: ISBN 9784101010137, 夏目漱石『こころ』(新潮文庫) |
| `openlibrary-isbn-no-match.json` | ISBN lookup with no match: `docs` empty | Recorded: ISBN 9780999999998 |
| `openlibrary-search-hit.json` | Title and author search: 20 works, editions with and without ISBNs, covers, odd dates ("xxxx", "1893?") | Recorded: title "Pride and Prejudice", author "Austen" |
| `openlibrary-search-no-match.json` | Search with no match | Recorded: title "Zzyzx Qwvx Plmko", author "Nobody Atall" |
| `openlibrary-malformed.json` | JSON cut off mid-document | The first 300 bytes of `openlibrary-isbn-hit.json`, cut by `record.sh` |
| `openlibrary-search-duplicates.json` | One edition under two works, listed by ISBN-10 in one and ISBN-13 in the other, plus two editions without an ISBN | Constructed from `openlibrary-search-hit.json` values |
| `openbd-hit.json` | ISBN hit with a publisher's ONIX record: kana reading, author and translator roles, description, cover, language | Recorded: ISBN 9784334751364, カフカ『変身 掟の前で 他2編』(光文社古典新訳文庫) |
| `openbd-hit-sparse.json` | A library-catalogue record: name inverted with life dates, no roles, no cover, no description | Recorded: ISBN 9784003101117, 夏目漱石『こころ』(岩波文庫) |
| `openbd-no-match.json` | No match: `[null]` | Recorded: ISBN 9784999999996 |
| `openbd-malformed.json` | JSON cut off mid-document | The first 300 bytes of `openbd-hit.json`, cut by `record.sh` |
| `openbd-markup.json` | Hostile values: markup and entities in the title, a link around a name, a bidi override and a control character in another, a 300-character publisher, a junk language code, a description with paragraphs, a script and an entity-encoded script, a cover on another host | Constructed from `openbd-hit.json` |
