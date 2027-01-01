#!/bin/bash
# sim.sh KIND OUT TEST...: runs each playback test on its own; a test that does not end within 75 s is caught with the debugger.
KIND=$1; OUT=$2; shift 2
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
save() {   # the results so far, on the ci-check branch, without touching this checkout
  D=$(mktemp -d); mkdir "$D/check"
  for f in "$OUT"/*.txt; do tail -c 300000 "$f" > "$D/check/$(basename "$f")"; done
  ( cd "$D" && git init -q && git add -A && git -c user.name=ci -c user.email=ci@example.com commit -qm "$1" \
    && limit 90 git push -qf "https://x-access-token:$GH_TOKEN@github.com/$GITHUB_REPOSITORY" HEAD:refs/heads/ci-check ) 2>&1 | grep -v token | tail -2
}
UDID=$(xcrun simctl list devices available | grep -m1 -E "$KIND" | grep -oE '[0-9A-F-]{36}')
if [ -z "$UDID" ]; then
  T=$(xcrun simctl list devicetypes | grep "iPad Pro" | grep "11-inch" | tail -1 | grep -oE 'com\.apple[^)]*')
  R=$(xcrun simctl list runtimes | grep -E "^iOS" | tail -1 | grep -oE 'com\.apple[^ ]*$')
  UDID=$(xcrun simctl create "$KIND test" "$T" "$R")
fi
xcrun simctl boot "$UDID" || true
limit 600 xcrun simctl bootstatus "$UDID" | tail -1; date; echo booted > "$OUT/boot.txt"; save booted
for T in "$@"; do     # T: one test, or several joined with + (run in the same app, in alphabetical order)
  L=$OUT/test-$T.txt
  ONLY=(); for N in ${T//+/ }; do ONLY+=("-only-testing:IPTVTests/PlaybackTests/$N"); done
  xcodebuild test-without-building -project IPTV.xcodeproj -scheme IPTV -derivedDataPath /tmp/dd -destination "id=$UDID" \
    -parallel-testing-enabled NO -collect-test-diagnostics never "${ONLY[@]}" > "$L" 2>&1 & X=$!
  LAST=""; Z=0
  for i in $(seq 100); do
    sleep 4; kill -0 $X 2>/dev/null || break
    [ $((i % 30)) = 0 ] && save "$T running $i"
    grep -q "Executed .* test" "$L" && break
    NOW=$(grep -E "Test Case.*(started|passed|failed)" "$L" | tail -1)
    if [ -n "$NOW" ] && [ "$NOW" = "$LAST" ]; then Z=$((Z+1)); else Z=0; LAST=$NOW; fi
    if [ $Z = 24 ]; then
      P=$(pgrep -f "IPTV.app/IPTV" | head -1); echo "STUCK $NOW pid $P"
      limit 90 lldb -p "$P" --batch -o "thread backtrace all" > "$OUT/stack-$T.txt" 2>&1 || true
      break
    fi
  done
  save "$T"
  sleep 2; kill -9 $X 2>/dev/null; pkill -9 xcodebuild; pkill -9 -f "IPTV.app/IPTV"
  grep -E "error:|PLAYBACK|Playback.*(passed|failed)|did not open" "$L" | grep -v libvlc | awk '!x[$0]++' | cut -c1-500
done
exit 0
