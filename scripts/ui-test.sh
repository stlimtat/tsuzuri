#!/usr/bin/env bash
# Builds the iOS app and runs its UI flow tests (XCUITest, scheme TsuzuriUITests) in the iOS Simulator, unsigned.
# Usage: scripts/ui-test.sh [simulator name or UDID] [extra xcodebuild args]   (default simulator: iPhone 17)
# Needs Xcode with an iOS Simulator runtime and the named simulator, so scripts/test.sh runs it only when asked
# for by name (`scripts/test.sh UI`). Builds for this Mac's architecture (x86_64 on Intel, arm64 on Apple silicon).
set -euo pipefail
cd "$(dirname "$0")/../Apps/iOS"

simulator="${1:-iPhone 17}"
shift || true

# A fresh CI runner can list no simulators for a while, and xcodebuild gives up on the destination after a minute. So
# wait for the simulator to be listed (UI_TEST_SIMULATOR_WAIT seconds, default 300), then for it to boot.
udid_of() {
  xcrun simctl list devices available -j | python3 -c '
import json, sys
def version(runtime): return [int(n) for n in runtime.rsplit("iOS-", 1)[1].split("-")]
found = [(version(r), d["udid"]) for r, ds in json.load(sys.stdin)["devices"].items() if ".iOS-" in r
         for d in ds if sys.argv[1] in (d["name"], d["udid"])]
print(max(found)[1] if found else "")' "$1"
}
deadline=$((SECONDS + ${UI_TEST_SIMULATOR_WAIT:-300}))
until udid="$(udid_of "$simulator")" && [[ -n "$udid" ]]; do
  if ((SECONDS >= deadline)); then
    echo "No available iOS simulator is called '$simulator'. Available ones:" >&2
    xcrun simctl list devices available >&2 || true
    exit 1
  fi
  echo "Waiting for the simulator '$simulator' to be listed..."
  sleep 5
done
xcrun simctl bootstatus "$udid" -b
destination="platform=iOS Simulator,id=$udid"

out="${TMPDIR:-/tmp}/tsuzuri-ui-test"
mkdir -p "$out"
log="$out/xcodebuild.log"
# On a busy machine the test runner can fail to start, before any test has run. That says nothing of the app, so the
# simulator is started afresh and the tests are run again, three times in all. A test that ran and failed is not.
for try in 1 2 3; do
  results="$out/results-$(date +%Y%m%d-%H%M%S)-$try.xcresult"
  if xcodebuild test -project Tsuzuri.xcodeproj -scheme TsuzuriUITests -configuration Debug \
    -destination "$destination" -derivedDataPath "$out/derived" -resultBundlePath "$results" \
    ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO "$@" 2>&1 | tee "$log"; then
    break
  fi
  if ((try == 3)) || grep -q "^Test Case .* started" "$log" || ! grep -q "failed to initialize for UI testing" "$log"; then
    exit 1
  fi
  echo "The test runner didn't start, so no test ran: trying again."
  xcrun simctl shutdown "$udid" || true
  xcrun simctl bootstatus "$udid" -b
done

# With UI_TEST_RUN_ALL_LISTED=1, every test named with -only-testing must have run, not been skipped: a renamed test
# matches nothing, and a test that skips on this device proves nothing, yet either leaves the run green.
if [[ "${UI_TEST_RUN_ALL_LISTED:-}" == 1 ]]; then
  listed=0
  for arg in "$@"; do [[ "$arg" == -only-testing:* ]] && listed=$((listed + 1)); done
  ran="$(xcrun xcresulttool get test-results summary --path "$results" --compact \
    | python3 -c 'import json, sys; s = json.load(sys.stdin); print(s["passedTests"] + s["failedTests"] + s["expectedFailures"])')"
  if ((ran != listed)); then
    echo "$listed tests were listed with -only-testing, but $ran ran." >&2
    exit 1
  fi
fi
