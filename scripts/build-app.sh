#!/usr/bin/env bash
# Builds the iOS app for the iOS Simulator, unsigned. Usage: scripts/build-app.sh [extra xcodebuild args]
# A target build (not a scheme build) so it works without a simulator runtime installed.
# The index is only for editing in Xcode. In a target build Xcode 27 gives it an empty path, which fails the build.
set -euo pipefail
cd "$(dirname "$0")/../Apps/iOS"

out="${TMPDIR:-/tmp}/tsuzuri-build-app"
xcodebuild build -project Tsuzuri.xcodeproj -target Tsuzuri -configuration Debug -sdk iphonesimulator \
  ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO \
  SYMROOT="$out/sym" OBJROOT="$out/obj" "$@"
