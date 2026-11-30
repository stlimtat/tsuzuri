#!/usr/bin/env bash
# Records the catalog responses in this folder from Open Library and openBD (see README.md). Run it by hand when a
# catalog changes its JSON, then update the BookLookup tests that read the changed files. Tests never use the network.
# The queries match the ones BookLookup sends.
set -euo pipefail
cd "$(dirname "$0")"

fields=key,title,author_name,subject,editions,editions.key,editions.title,editions.isbn,editions.publisher
fields+=,editions.publish_date,editions.language,editions.cover_i
openlibrary="https://openlibrary.org/search.json?fields=$fields&limit=20"
openbd="https://api.openbd.jp/v1/get"

record() { # record <file> <url>
  curl --fail --silent --show-error --output "$1" "$2"
  echo "recorded $1"
}

record openlibrary-isbn-hit.json "$openlibrary&isbn=9780141439518"
record openlibrary-isbn-japanese-hit.json "$openlibrary&isbn=9784101010137"
record openlibrary-isbn-no-match.json "$openlibrary&isbn=9780999999998"
record openlibrary-work.json "https://openlibrary.org/works/OL66554W.json"
record openlibrary-search-hit.json "$openlibrary&title=Pride%20and%20Prejudice&author=Austen"
record openlibrary-search-no-match.json "$openlibrary&title=Zzyzx%20Qwvx%20Plmko&author=Nobody%20Atall"
record openbd-hit.json "$openbd?isbn=9784334751364"
record openbd-hit-sparse.json "$openbd?isbn=9784003101117"
record openbd-no-match.json "$openbd?isbn=9784999999996"

# A response cut off mid-document, as a dropped connection or a catalog's error page in place of JSON would leave it.
head -c 300 openlibrary-isbn-hit.json > openlibrary-malformed.json
head -c 300 openbd-hit.json > openbd-malformed.json
