#!/bin/bash
# Runs the screen test on one simulator and keeps its pictures.  usage: shots.sh <name> <simulator id>
# The test lives in the app itself: driving the app from outside (XCUITest) freezes the Mac of the workflow.
NAME=$1 ID=$2 OUT=/tmp/shots-$1
mkdir -p "$OUT"
[ -n "$ID" ] || { echo "no simulator for $NAME"; exit 0; }
say() { gtimeout 10 gh api "repos/$GITHUB_REPOSITORY/statuses/$GITHUB_SHA" -f state=pending -f context="$NAME" -f description="${1:0:138}" > /dev/null 2>&1; }
# What the Mac is busy with; one that stays swamped for three minutes is relieved, so that the step can end.
watch() {
  local n=0 over=0 L
  while sleep 5; do
    L=$(sysctl -n vm.loadavg | cut -d' ' -f2 | cut -d. -f1); n=$((n + 1))
    { echo "== $(date +%T) load $L"; ps -Aceo pcpu,comm -r | sed -n 2,9p; echo "-- count"; ps -Aceo comm | sort | uniq -c | sort -rn | head -5; } >> "$OUT/trace.txt"
    [ $((n % 3)) = 0 ] && say "$(date +%M:%S) $L | $(ls "$OUT" | grep -c png) png | $(ps -Aceo pcpu,comm -r | sed -n 2,6p | awk '{printf "%d %s; ", $1, $2}')" &
    [ "$L" -gt 120 ] && over=$((over + 1)) || over=0
    [ $over -gt 36 ] && { echo SWAMPED; pkill -9 ffmpeg; pkill -9 xcodebuild; gtimeout 60 xcrun simctl shutdown "$ID"; return; }
  done
}
# The test asks for a picture with an empty file and goes on once it is gone.
photograph() {
  while sleep 0.2; do
    for w in "$OUT"/*.want; do
      [ -f "$w" ] || continue
      gtimeout 12 xcrun simctl io "$ID" screenshot "${w%.want}.png" > /dev/null 2>&1
      rm -f "$w"
    done
  done
}
say start
watch & WATCH=$!
photograph & PHOTO=$!
cd "$(dirname "$0")/../.." || exit 1
python3 -I Tests/demo/server.py /tmp/clips > "$OUT/server.txt" 2>&1 < /dev/null &
SERVER=$!
TEST_RUNNER_SHOTS="$OUT/$NAME" gtimeout -k 10 900 xcodebuild test-without-building -project IPTV.xcodeproj -scheme IPTV -destination "id=$ID" -derivedDataPath /tmp/dd \
  -only-testing:IPTVTests/ScreensTests -parallel-testing-enabled NO -collect-test-diagnostics never > /tmp/t.txt 2>&1
echo "test ended: $?"
grep -E "error:|turn:|Test Case .*(passed|failed)" /tmp/t.txt | grep -v libvlc | sort -u | cut -c1-300 | head -40
tail -3 /tmp/t.txt | cut -c1-300
kill $WATCH $PHOTO $SERVER; pkill ffmpeg
gtimeout 30 xcrun simctl shutdown "$ID"
cd "$OUT" && for f in *.png; do sips -Z 1100 -s format jpeg "$f" --out "${f%.png}.jpg" > /dev/null && rm "$f"; done; ls
tail -5 server.txt
exit 0
