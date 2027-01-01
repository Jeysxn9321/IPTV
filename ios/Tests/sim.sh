#!/bin/bash
# sim.sh KIND OUT TEST...: runs each playback test on its own; a test that does not end within 75 s is caught with the debugger.
KIND=$1; OUT=$2; shift 2
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
UDID=$(xcrun simctl list devices available | grep -m1 -E "$KIND" | grep -oE '[0-9A-F-]{36}')
if [ -z "$UDID" ]; then
  T=$(xcrun simctl list devicetypes | grep "iPad Pro" | grep "11-inch" | tail -1 | grep -oE 'com\.apple[^)]*')
  R=$(xcrun simctl list runtimes | grep -E "^iOS" | tail -1 | grep -oE 'com\.apple[^ ]*$')
  UDID=$(xcrun simctl create "$KIND test" "$T" "$R")
fi
xcrun simctl boot "$UDID" || true
limit 600 xcrun simctl bootstatus "$UDID" | tail -1
for T in "$@"; do
  L=$OUT/test-$T.txt
  xcodebuild test-without-building -project IPTV.xcodeproj -scheme IPTV -derivedDataPath /tmp/dd -destination "id=$UDID" \
    -parallel-testing-enabled NO -collect-test-diagnostics never -only-testing:IPTVTests/PlaybackTests/$T > "$L" 2>&1 & X=$!
  Z=0
  for i in $(seq 70); do
    sleep 5; kill -0 $X 2>/dev/null || break
    grep -q "$T.*started" "$L" && Z=$((Z+1))
    grep -qE "$T.*(passed|failed)" "$L" && break
    if [ $Z = 15 ]; then
      P=$(pgrep -f "IPTV.app/IPTV" | head -1); echo "STUCK $T pid $P"
      limit 90 lldb -p "$P" --batch -o "thread backtrace all" > "$OUT/stack-$T.txt" 2>&1 || true
      break
    fi
  done
  sleep 3; kill -9 $X 2>/dev/null; pkill -9 xcodebuild; pkill -9 -f "IPTV.app/IPTV"
  grep -E "error:|PLAYBACK|$T.*(passed|failed)|did not open" "$L" | grep -v libvlc | awk '!x[$0]++' | cut -c1-500
done
exit 0
