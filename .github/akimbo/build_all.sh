#!/bin/bash
# Full hub build on any Mac (NoMac via `nomac run`, or a GitHub runner):
#   unsigned LiveContainer.ipa + LiveContainer+SideStore.ipa, then simulator screenshots of the 3 tabs.
# Usage: build_all.sh <repo checkout dir> <out dir>
set -uo pipefail
SRC="$(cd "$1" && pwd)"; mkdir -p "$2"; OUT="$(cd "$2" && pwd)"
cd "$SRC"
git log -1 --format='%H %s' > "$OUT/commit.txt" 2>/dev/null || true
bash .github/akimbo/select_xcode.sh 2>&1 | tee "$OUT/xcode.txt"
export scheme=LiveContainer archive_path=archive
status=0

echo "== archive (device, unsigned)"
xcodebuild archive -archivePath "$archive_path" -scheme "$scheme" -project LiveContainer.xcodeproj \
  -sdk iphoneos -arch arm64 -configuration Release > "$OUT/build.log" 2>&1
rc=$?; grep -E "error:|\*\* (ARCHIVE|BUILD)" "$OUT/build.log" | sort -u | head -40
if [ $rc = 0 ]; then
  echo "== package IPA"
  command -v wget >/dev/null || brew install -q wget
  command -v ldid >/dev/null || brew install -q ldid
  sh .github/build_github.sh > "$OUT/ipa.log" 2>&1 || { tail -30 "$OUT/ipa.log"; status=1; }
  cp -f LiveContainer.ipa "LiveContainer+SideStore.ipa" "$OUT/" 2>/dev/null
  unzip -l "$OUT/LiveContainer.ipa" | grep -E "PlugIns/LiveProcess.appex/LiveProcess$" \
    && echo "LiveProcess extension: present" || { echo "LiveProcess extension: MISSING"; status=1; }
  unzip -l "$OUT/LiveContainer+SideStore.ipa" | grep -E "Frameworks/SideStoreApp.framework/SideStore$" || true
  unzip -l "$OUT/LiveContainer.ipa" | grep "\.appex/Info.plist$" > "$OUT/appex.txt"
else
  status=1
fi

echo "== simulator build"
xcodebuild build -scheme "$scheme" -project LiveContainer.xcodeproj -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath dd \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO > "$OUT/sim.log" 2>&1
rc=$?; grep -E "error:|\*\* BUILD" "$OUT/sim.log" | sort -u | head -40
if [ $rc = 0 ]; then
  bash .github/akimbo/screenshots.sh dd/Build/Products/Debug-iphonesimulator/LiveContainer.app "$OUT/shots" || status=1
else
  status=1
fi
ls -la "$OUT" "$OUT/shots" 2>/dev/null
exit $status
