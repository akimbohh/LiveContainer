#!/bin/bash
# Pick the newest full Xcode on the runner (upstream pins Xcode 27.x on its own runner).
set -e
ls -d /Applications/Xcode*.app
X=$(ls -d /Applications/Xcode_*.app | grep -v -i beta | sort -V | tail -1)
[ -n "$X" ] || X=$(ls -d /Applications/Xcode*.app | sort -V | tail -1)
sudo xcode-select -s "$X"
xcodebuild -version
xcrun simctl list runtimes | grep iOS || true
