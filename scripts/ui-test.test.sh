#!/usr/bin/env bash
# Tests scripts/ui-test.sh with stand-ins for xcrun and xcodebuild: a test runner that never started is tried again,
# and a test that failed is not.
set -euo pipefail
cd "$(dirname "$0")/.."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat > "$work/bin/xcrun" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_DIR/xcrun.log"
if [[ "$*" == "simctl list"* ]]; then
  echo '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-5":[{"name":"iPhone 17","udid":"SIM"}]}}'
fi
STUB
# Prints, and exits as, the file for this run says: 1, 2, 3...
cat > "$work/bin/xcodebuild" <<'STUB'
#!/usr/bin/env bash
run=$(($(cat "$STUB_DIR/runs" 2>/dev/null || echo 0) + 1))
echo "$run" > "$STUB_DIR/runs"
echo "$*" | tr ' ' '\n' | grep -A1 -- '-resultBundlePath' | tail -1 >> "$STUB_DIR/results"
output="$(cat "$STUB_DIR/run$run" 2>/dev/null || echo "** TEST SUCCEEDED **")"
echo "$output"
[[ "$output" != *FAILED* ]]
STUB
chmod +x "$work/bin/"*

failures=0
# expect <name> <ok|fails> <runs of xcodebuild> <output of each run...>
expect() {
  local name="$1" outcome="$2" runs="$3" dir got=ok n=0
  shift 3
  dir="$(mktemp -d "$work/case.XXXX")"
  for output in "$@"; do n=$((n + 1)); printf '%s\n' "$output" > "$dir/run$n"; done
  STUB_DIR="$dir" TMPDIR="$dir" PATH="$work/bin:$PATH" bash scripts/ui-test.sh > "$dir/log" 2>&1 || got=fails
  if [[ "$got" == "$outcome" && "$(cat "$dir/runs")" == "$runs" && "$(sort -u "$dir/results" | wc -l | tr -d ' ')" == "$runs" ]]; then
    echo "ok: $name"
  else
    echo "FAILED: $name: $got after $(cat "$dir/runs") runs, expected $outcome after $runs" >&2
    cat "$dir/log" >&2
    failures=$((failures + 1))
  fi
}

dead='TsuzuriUITests-Runner (1) encountered an error (The test runner failed to initialize for UI testing. (Underlying Error: Timed out waiting for AX loaded notification))
** TEST FAILED **'
failed="Test Case '-[TsuzuriUITests.LibraryFlowTests testA]' started.
Test Case '-[TsuzuriUITests.LibraryFlowTests testA]' failed (1.0 seconds).
** TEST FAILED **"
expect "tests that pass run once" ok 1
expect "a runner that didn't start is tried again" ok 2 "$dead"
expect "a runner that never starts fails, after three tries" fails 3 "$dead" "$dead" "$dead"
expect "a test that failed is not tried again" fails 1 "$failed"
expect "nor one that failed before the runner was lost" fails 1 "$failed
$dead"
expect "nor a build that failed" fails 1 "** BUILD FAILED **"
exit "$((failures > 0))"
