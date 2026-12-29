#!/usr/bin/env bash
# Adds the app's new UI strings to its String Catalog (Apps/iOS/Tsuzuri/Localizable.xcstrings) and marks the ones the
# code no longer uses as stale, as building in Xcode does. Command-line builds extract the strings but leave the
# catalog alone, so run this after changing UI text and commit the catalog. Usage: scripts/sync-strings.sh
set -euo pipefail
cd "$(dirname "$0")/.."

out="${TMPDIR:-/tmp}/tsuzuri-build-app"
scripts/build-app.sh -quiet
objects="$out/obj/Tsuzuri.build/Debug-iphonesimulator/Tsuzuri.build/Objects-normal/$(uname -m)"
# Only the app's current sources: the objects directory keeps the strings of files that were deleted since.
stringsdata=()
for source in Apps/iOS/Tsuzuri/*.swift Apps/iOS/LibraryDebug/*.swift; do
  stringsdata+=(--stringsdata "$objects/$(basename "$source" .swift).stringsdata")
done
xcrun xcstringstool sync Apps/iOS/Tsuzuri/Localizable.xcstrings "${stringsdata[@]}"
