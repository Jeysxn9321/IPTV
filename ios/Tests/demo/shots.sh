#!/bin/bash
# Runs the screen tests on one simulator and keeps their pictures.  usage: shots.sh <name> <simulator id>
NAME=$1 ID=$2 OUT=/tmp/shots-$1
mkdir -p "$OUT"
[ -n "$ID" ] || { echo "no simulator for $NAME"; exit 0; }
python3 -I "$(dirname "$0")/server.py" /tmp/clips > /tmp/server.txt 2>&1 < /dev/null &
SERVER=$!
pulse() {
  while sleep 15; do
    D="$(date +%M:%S) load $(sysctl -n vm.loadavg | cut -d' ' -f2) free $(memory_pressure -Q | tail -1 | grep -oE '[0-9]+%') swap $(sysctl -n vm.swapusage | awk '{print $6}') | $(ps -Aceo rss,pcpu,comm -m | sed -n 2,5p | awk '{printf "%dM %d%% %s; ", $1/1024, $2, $3}')"
    gtimeout 10 gh api "repos/$GITHUB_REPOSITORY/statuses/$GITHUB_SHA" -f state=pending -f context="$NAME" -f description="${D:0:138}" > /dev/null 2>&1
  done
}
pulse & PULSE=$!
cd "$(dirname "$0")/../.." || exit 1
gtimeout 150 xcrun simctl bootstatus "$ID" -b | tail -1
gtimeout -k 10 560 xcodebuild test-without-building -project IPTV.xcodeproj -scheme Screens -destination "id=$ID" -derivedDataPath /tmp/dd \
  -parallel-testing-enabled NO -collect-test-diagnostics never -resultBundlePath "/tmp/$NAME.xcresult" > "/tmp/t-$NAME.txt" 2>&1
echo "tests ended: $?"
grep -E "error:|Test Case .*(passed|failed)|Executed" "/tmp/t-$NAME.txt" | grep -v libvlc | sort -u | cut -c1-300 | head -40
tail -3 "/tmp/t-$NAME.txt" | cut -c1-300
gtimeout 20 xcrun simctl io "$ID" screenshot "$OUT/$NAME-last.png" > /dev/null 2>&1
gtimeout 60 xcrun xcresulttool export attachments --path "/tmp/$NAME.xcresult" --output-path "/tmp/out-$NAME" > /dev/null
python3 -I - "/tmp/out-$NAME" "$OUT" "$NAME" <<'P'
import json, os, shutil, sys
src, dst, name = sys.argv[1:]
for t in json.load(open(os.path.join(src, "manifest.json"))):
    for a in t["attachments"]:
        label = a.get("suggestedHumanReadableName", a["exportedFileName"]).split("_")[0]
        if label.startswith("shot-"):
            shutil.copy(os.path.join(src, a["exportedFileName"]), os.path.join(dst, f"{name}-{label[5:]}.png"))
P
kill $PULSE $SERVER; pkill -P $SERVER ffmpeg
gtimeout 30 xcrun simctl shutdown "$ID"
cd "$OUT" && for f in *.png; do sips -Z 1100 -s format jpeg "$f" --out "${f%.png}.jpg" > /dev/null && rm "$f"; done; ls
tail -5 /tmp/server.txt
exit 0
