#!/usr/bin/env bash
# Tests scripts/verdict.sh against a stand-in for gh that answers from files and logs what is posted.
set -euo pipefail
cd "$(dirname "$0")/.."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
sha=1111111111111111111111111111111111111111
other=2222222222222222222222222222222222222222
iphone="UI flow tests (iOS Simulator)"
ipad="UI flow tests (iPad Simulator)"

cat > "$work/gh" <<'STUB'
#!/usr/bin/env bash
dir="$(dirname "$0")"
case "$*" in
  *"/pulls/"*) cat "$dir/pull" ;;
  *"/check-runs"*) cat "$dir/green" ;;
  *"/comments"*)
    echo comment >> "$dir/posted"
    for arg in "$@"; do [[ "$arg" != body=@* ]] || cat "${arg#body=@}" >> "$dir/body"; done
    echo https://example.com/comment ;;
  *"/statuses/"*) echo "$*" >> "$dir/posted" ;;
  *) echo "unexpected: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$work/gh"
echo "Drove the app." > "$work/evidence.md"
: > "$work/empty.md"

check() { # check <name> <condition...>
  local name="$1"
  shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; failures=$((failures + 1)); fi
}

run() { # run <pull state and head> <green jobs> <verdict.sh args...>; sets $got
  printf '%s\n' "$1" > "$work/pull"
  printf '%s\n' "$2" > "$work/green"
  shift 2
  : > "$work/posted"
  : > "$work/body"
  got=pass
  GH="$work/gh" bash scripts/verdict.sh "$@" >/dev/null 2>&1 || got=fail
}

posted() { [[ "$got" == pass ]] && grep -q comment "$work/posted" && grep -Fq "statuses/$sha -f state=$1 -f context=Verifier" "$work/posted"; }
refused() { [[ "$got" == fail && ! -s "$work/posted" ]]; }

run "open $sha" "$iphone"$'\n'"$ipad" 7 "$sha" PASS "$work/evidence.md"
check "a PASS with both UI jobs green" posted success
check "the comment holds the evidence" grep -q "Drove the app." "$work/body"

run "open $sha" "$iphone" 7 "$sha" PASS "$work/evidence.md"
check "no PASS while a UI job isn't green" refused

run "open $sha" "" 7 "$sha" PASS "$work/evidence.md" --ui-on-mac
check "a PASS with the UI tests run on a Mac" posted success
check "the comment says they ran on a Mac" grep -q "run on a Mac" "$work/body"

run "open $sha" "" 7 "$sha" FAIL "$work/evidence.md"
check "a FAIL needs no UI job" posted failure

run "open $other" "$iphone"$'\n'"$ipad" 7 "$sha" PASS "$work/evidence.md"
check "no verdict on a commit that isn't the latest" refused

run "closed $sha" "$iphone"$'\n'"$ipad" 7 "$sha" PASS "$work/evidence.md"
check "no verdict on a closed pull request" refused

run "open $sha" "$iphone"$'\n'"$ipad" 7 "$sha" PASS "$work/empty.md"
check "no verdict without evidence" refused

run "open $sha" "$iphone"$'\n'"$ipad" 7 "$sha" MAYBE "$work/evidence.md"
check "no verdict but PASS or FAIL" refused

run "open $sha" "$iphone"$'\n'"$ipad" 7 "${sha:0:8}" PASS "$work/evidence.md"
check "no verdict on a shortened SHA" refused

[[ $failures -eq 0 ]] && echo "All verdict cases passed." || { echo "$failures verdict case(s) failed."; exit 1; }
