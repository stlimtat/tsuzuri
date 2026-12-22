#!/usr/bin/env bash
# Vendors the pinned HTML, CSS and XML Tree-sitter grammars into Packages/ContentEditor: each grammar's generated C
# parser, its scanner and licence into Sources/TreeSitter<NAME>, and its highlight queries into
# Sources/ContentEditor/Grammars. Rerun it to reproduce or review the vendored tree; change a commit to upgrade.
#
# Runestone 0.5.2 reads grammars through Tree-sitter 0.20.9, which takes ABI 13 and 14. A grammar generated for a newer
# ABI is generated again from its pinned src/grammar.json with `tree-sitter generate --abi 14`, which needs the
# tree-sitter CLI (`brew install tree-sitter-cli`; vendored with 0.27.3).
#
# Two edits to the upstream files, so they build here and Runestone reads them:
# - XML's scanner includes ../../common/scanner.h, copied beside it as common_scanner.h.
# - XML's highlights use #any-of?, which Runestone 0.5.2 doesn't know and so drops the pattern; it becomes #match?.
#
# Usage: scripts/vendor-tree-sitter-grammars.sh
set -euo pipefail
cd "$(dirname "$0")/.."

# name, repository, commit (the revisions simonbs/TreeSitterLanguages pins), grammar directory in the repository
grammars=(
  "HTML https://github.com/tree-sitter/tree-sitter-html 73a3947324f6efddf9e17c0ea58d454843590cc0 ."
  "CSS https://github.com/tree-sitter/tree-sitter-css dda5cfc5722c429eaba1c910ca32c2c0c5bb1a3f ."
  "XML https://github.com/tree-sitter-grammars/tree-sitter-xml 5000ae8f22d11fbe93939b05c1e37cf21117162d xml"
)
abi=14
sources=Packages/ContentEditor/Sources
queries=$sources/ContentEditor/Grammars

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$queries"

for line in "${grammars[@]}"; do
  read -r name url commit dir <<<"$line"
  lower="$(tr '[:upper:]' '[:lower:]' <<<"$name")"
  repo="$work/$lower"
  # Fetched by commit, so git's object hashes check what arrives.
  git init -q "$repo"
  git -C "$repo" fetch -q --depth 1 "$url" "$commit"
  git -C "$repo" -c advice.detachedHead=false checkout -q FETCH_HEAD
  [[ "$(git -C "$repo" rev-parse HEAD)" == "$commit" ]]

  src="$repo/$dir/src"
  if ! grep -q "^#define LANGUAGE_VERSION $abi\$" "$src/parser.c"; then
    (cd "$src/.." && tree-sitter generate --abi "$abi" src/grammar.json)
    grep -q "^#define LANGUAGE_VERSION $abi\$" "$src/parser.c"
  fi

  dest="$sources/TreeSitter$name"
  rm -rf "$dest/tree_sitter"
  rm -f "$dest"/*.c "$dest"/*.h "$dest/LICENSE"
  mkdir -p "$dest/include"
  cp "$src/parser.c" "$src/scanner.c" "$repo/LICENSE" "$dest/"
  cp -R "$src/tree_sitter" "$dest/"
  if [[ -f "$src/tag.h" ]]; then cp "$src/tag.h" "$dest/"; fi
  cat >"$dest/include/TreeSitter$name.h" <<EOF
#ifndef TREE_SITTER_${name}_H
#define TREE_SITTER_${name}_H

typedef struct TSLanguage TSLanguage;

/// The $lower grammar, vendored by scripts/vendor-tree-sitter-grammars.sh at $commit.
const TSLanguage *tree_sitter_$lower(void);

#endif
EOF

  query_dir="$repo/queries"
  [[ -d "$query_dir/$lower" ]] && query_dir="$query_dir/$lower"
  cp "$query_dir/highlights.scm" "$queries/$lower-highlights.scm"
  if [[ -f "$query_dir/injections.scm" ]]; then cp "$query_dir/injections.scm" "$queries/$lower-injections.scm"; fi
done

cp "$work/xml/common/scanner.h" "$sources/TreeSitterXML/common_scanner.h"
sed -i '' 's|#include "../../common/scanner.h"|#include "common_scanner.h"|' "$sources/TreeSitterXML/scanner.c"
perl -0pi -e 's/\(#any-of\? \@constant\.builtin\s+"&amp;" "&lt;" "&gt;" "&quot;" "&apos;"\)/(#match? \@constant.builtin "^&(amp|lt|gt|quot|apos);\$")/' \
  "$queries/xml-highlights.scm"
if grep -q '#any-of?' "$queries"/*.scm; then echo "a query still uses #any-of?" >&2; exit 1; fi
echo "Vendored the HTML, CSS and XML grammars."
