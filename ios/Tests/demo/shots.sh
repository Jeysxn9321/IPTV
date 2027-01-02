#!/bin/bash
# Runs the screen tests on one simulator, one at a time, and keeps their pictures.  usage: shots.sh <name> <simulator id>
NAME=$1 ID=$2 OUT=/tmp/shots-$1 STAGE=/tmp/stage-$1
mkdir -p "$OUT"
[ -n "$ID" ] || { echo "no simulator for $NAME"; exit 0; }
say() { gtimeout 10 gh api "repos/$GITHUB_REPOSITORY/statuses/$GITHUB_SHA" -f state=pending -f context="$1" -f description="${2:0:138}" > /dev/null 2>&1; }
stage() { echo "$1" > "$STAGE"; echo "$(date +%T) $1"; say "$NAME-stage" "$(date +%M:%S) $1"; }
load() { sysctl -n vm.loadavg | cut -d' ' -f2 | cut -d. -f1; }
# What the Mac is busy with, every 5 s. A Mac that is being swamped is relieved before it stops answering, so that the step can end.
watch() {
  local n=0 L
  while sleep 5; do
    L=$(load); n=$((n + 1))
    { echo "== $(date +%T) load $L $(cat "$STAGE")"; ps -Aceo pcpu,comm -r | sed -n 2,9p; echo "-- count"; ps -Aceo comm | sort | uniq -c | sort -rn | head -6; } > /tmp/now.txt
    cat /tmp/now.txt >> "$OUT/trace.txt"
    [ $((n % 2)) = 0 ] && say "$NAME" "$(date +%M:%S) $L | $(ps -Aceo pcpu,comm -r | sed -n 2,6p | awk '{printf "%d %s; ", $1, $2}')| $(ps -Aceo comm | sort | uniq -c | sort -rn | head -3 | awk '{printf "%dx%s ", $1, $2}')" &
    if [ "$L" -gt "$(grep -q boot "$STAGE" && echo 300 || echo 120)" ]; then
      echo "SWAMPED" | tee -a "$OUT/trace.txt" > "/tmp/swamped-$NAME"
      pkill -9 ffmpeg; pkill -9 xcodebuild
      gtimeout 60 xcrun simctl shutdown "$ID"
      say "$NAME-stage" "$(date +%M:%S) swamped at $L during $(cat "$STAGE")"
      return
    fi
  done
}
stage "before boot"
watch & WATCH=$!
cd "$(dirname "$0")/../.." || exit 1
stage "boot"
gtimeout 240 xcrun simctl bootstatus "$ID" -b | tail -1
for _ in $(seq 48); do [ "$(load)" -lt 10 ] && break; sleep 5; done
stage "booted, load $(load)"
python3 -I Tests/demo/server.py /tmp/clips > "$OUT/server.txt" 2>&1 < /dev/null &
SERVER=$!
for T in testScreens testSideways testTabletop; do
  [ -f "/tmp/swamped-$NAME" ] && break
  stage "$T"
  TEST_RUNNER_SHOTS="$OUT/$NAME" gtimeout -k 10 300 xcodebuild test-without-building -project IPTV.xcodeproj -scheme Screens -destination "id=$ID" -derivedDataPath /tmp/dd \
    -only-testing:"IPTVUITests/ScreensTests/$T" -parallel-testing-enabled NO -collect-test-diagnostics never > "/tmp/t-$NAME.txt" 2>&1
  echo "$T ended: $?"
  grep -E "error:|Test Case .*(passed|failed)" "/tmp/t-$NAME.txt" | grep -v libvlc | sort -u | cut -c1-300 | head -20
  tail -3 "/tmp/t-$NAME.txt" | cut -c1-300
done
stage "done"
kill $WATCH $SERVER; pkill ffmpeg
gtimeout 30 xcrun simctl shutdown "$ID"
cd "$OUT" && for f in *.png; do sips -Z 1100 -s format jpeg "$f" --out "${f%.png}.jpg" > /dev/null && rm "$f"; done; ls
tail -5 server.txt
exit 0
