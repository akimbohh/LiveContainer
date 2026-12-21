#!/bin/bash
# Usage: screenshots.sh <path/to/LiveContainer.app> <outdir>
# Boots an iPhone simulator, installs the app and captures each tab in light and dark mode.
# The app reads -AkimboTab <builds|apps|settings> and -AkimboDemo 1 (bundled sample feed) from launch args.
set -euo pipefail
APP="$1"; OUT="$2"; mkdir -p "$OUT"
BID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")
RT=$(xcrun simctl list runtimes -j | python3 -c 'import json,sys; r=[x for x in json.load(sys.stdin)["runtimes"] if x["platform"]=="iOS" and x["isAvailable"]]; print(r[-1]["identifier"])')
DT=$(xcrun simctl list devicetypes -j | python3 -c 'import json,sys; d=[x["identifier"] for x in json.load(sys.stdin)["devicetypes"] if x["name"].startswith("iPhone") and "Pro" in x["name"] and "Max" not in x["name"]]; print(d[-1])')
echo "runtime=$RT devicetype=$DT bundle=$BID"
UDID=$(xcrun simctl create akimbo "$DT" "$RT")
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4 || true
xcrun simctl install "$UDID" "$APP"
for mode in light dark; do
  xcrun simctl ui "$UDID" appearance "$mode"
  for tab in builds apps settings; do
    xcrun simctl terminate "$UDID" "$BID" 2>/dev/null || true
    xcrun simctl launch "$UDID" "$BID" -AkimboTab "$tab" -AkimboDemo 1
    sleep 8
    # Refuse to save a home-screen shot: the app must still be running (a launch crash means no hub UI).
    if ! xcrun simctl spawn "$UDID" launchctl list | grep -q "UIKitApplication:$BID"; then
      echo "ERROR: $BID is not running after launch ($tab, $mode); crash reports:"
      ls -t ~/Library/Logs/DiagnosticReports/ 2>/dev/null | grep -i livecontainer | head -3
      exit 1
    fi
    xcrun simctl io "$UDID" screenshot "$OUT/${tab}-${mode}.png"
  done
  # Home screen: shows the "Hub" name and icon.
  xcrun simctl terminate "$UDID" "$BID" 2>/dev/null || true
  sleep 3
  xcrun simctl io "$UDID" screenshot "$OUT/home-${mode}.png"
done
ls -la "$OUT"
