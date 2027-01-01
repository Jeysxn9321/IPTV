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
xcrun simctl boot "$UDID" > /dev/null 2>&1 || true
limit 240 xcrun simctl bootstatus "$UDID" > /tmp/boot.txt 2>&1; echo "booted $(date)"
for T in "$@"; do     # T: one test, or several joined with + (run in the same app, in alphabetical order)
  L=$OUT/test-$T.txt
  ONLY=(); for N in ${T//+/ }; do ONLY+=("-only-testing:IPTVTests/PlaybackTests/$N"); done
  xcodebuild test-without-building -project IPTV.xcodeproj -scheme IPTV -derivedDataPath /tmp/dd -destination "id=$UDID" \
    -parallel-testing-enabled NO -collect-test-diagnostics never "${ONLY[@]}" > "$L" 2>&1 & X=$!
  LAST=""; Z=0
  for i in $(seq 75); do
    sleep 4; kill -0 $X 2>/dev/null || break
    grep -q "Executed .* test" "$L" && break
    [ $((i % 8)) = 0 ] && echo "$((i * 4)) s: $(grep -E "Test Case|PLAYBACK" "$L" | grep -v libvlc | tail -1 | cut -c1-160)"
    NOW=$(grep -E "Test Case.*(started|passed|failed)" "$L" | tail -1)
    if [ -n "$NOW" ] && [ "$NOW" = "$LAST" ]; then Z=$((Z+1)); else Z=0; LAST=$NOW; fi
    if [ $Z = 24 ]; then
      P=$(pgrep -f "IPTV.app/IPTV" | head -1); echo "STUCK $NOW pid $P"
      limit 90 lldb -p "$P" --batch -o "thread backtrace all" > "$OUT/stack.txt" 2>&1 || true
      grep -E "thread #|frame #" "$OUT/stack.txt" | grep -vE "start_wqthread|_pthread" | cut -c1-210 | head -260
      break
    fi
  done
  sleep 2; kill -9 $X 2>/dev/null; pkill -9 xcodebuild; pkill -9 -f "IPTV.app/IPTV"
  grep -E "error:|PLAYBACK|Playback.*(passed|failed)|did not open" "$L" | grep -v libvlc | awk '!x[$0]++' | cut -c1-500
done
limit 30 xcrun simctl shutdown "$UDID" > /dev/null 2>&1; pkill -9 -f CoreSimulator; date; exit 0
