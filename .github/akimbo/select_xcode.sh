#!/bin/bash
# Pick Xcode 27.2 (what upstream LiveContainer pins; 27.3 RC's SDK clashes with LiveContainer/utils.h).
# Override with XCODE_WANT=<version prefix>. Works on GitHub runners (Xcode_27.2.app) and NoMac (Xcode.app).
WANT="${XCODE_WANT:-27.2}"
ls -d /Applications/Xcode*.app
X=$(ls -d /Applications/Xcode_${WANT}*.app /Applications/Xcode-${WANT}*.app 2>/dev/null | grep -viE "beta|candidate" | sort -V | tail -1)
if [ -n "$X" ]; then
  echo "Using $X"; sudo xcode-select -s "$X"
elif xcodebuild -version | grep -q "Xcode ${WANT}"; then
  echo "Default Xcode is already ${WANT}"
else
  X=$(ls -d /Applications/Xcode_*.app 2>/dev/null | grep -viE "beta|candidate" | sort -V | tail -1)
  [ -n "$X" ] && { echo "Using $X"; sudo xcode-select -s "$X"; }
fi
xcodebuild -version
xcrun simctl list runtimes | grep iOS || true
