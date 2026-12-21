#!/bin/bash
# Pick Xcode 27.2 (what upstream LiveContainer pins; 27.3 RC's SDK clashes with LiveContainer/utils.h).
# Override with XCODE_WANT=<version prefix>.
set -e
WANT="${XCODE_WANT:-27.2}"
ls -d /Applications/Xcode*.app
X=$(ls -d /Applications/Xcode_${WANT}*.app 2>/dev/null | grep -viE "beta|candidate" | sort -V | tail -1)
[ -n "$X" ] || X=$(ls -d /Applications/Xcode_*.app | grep -viE "beta|candidate" | sort -V | tail -1)
echo "Using $X"
sudo xcode-select -s "$X"
xcodebuild -version
xcrun simctl list runtimes | grep iOS || true
