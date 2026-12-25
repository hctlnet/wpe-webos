#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# A looping video under qemu, from the host, played by TVF's media server with a stand-in
# decoder that runs in real time (TVF tools/webmedia-test):
#   sh tests/mse/make-content.sh        # once
#   in TVF:  sh tools/webmedia-test/build.sh && build/webmedia-test/webmedia-test 300 > /tmp/wm.log 2>&1 &
#   here:    sh tests/mse/run-loop.sh [BUNDLE]
# Two servers have the file, one after the other: "ranges" knows byte ranges, as most servers
# do, "whole" (Python's own) answers every request with the whole file (patch 0012).
# Expected with both: three rounds that end at 3.9 s or later of 4 s (in the emulator the page
# may read the position a little too early), "event ended" after the fourth, then "back at 1 s after the
# end, still paused" (patch 0016) and "ended again".
set -e
H=$(cd "$(dirname "$0")/../.." && pwd)
T=$H/tests/mse
C=$H/out/mse
B=${1:-$H/out/tvf-web-sdk-media-armhf}
Q=$H/out/tvf-web-sdk-media-qemu
[ -f "$C/test.mp4" ] || { echo "test content missing: sh tests/mse/make-content.sh"; exit 1; }
[ -x "$B/bin/tvf-web" ] || { echo "no bundle in $B"; exit 1; }
rm -rf "$Q" && cp -a "$B" "$Q" && rm -f "$Q/lib/libstdc++.so.6" "$Q/lib/libgcc_s.so.1"
ffmpeg -hide_banner -loglevel error -y -i "$C/test.mp4" -t 4 -c copy -movflags +faststart "$C/loop.mp4"
cp "$T/loop.html" "$C/"
srv=
trap 'kill $srv 2>/dev/null || true' EXIT
bad=0
for server in ranges whole; do
    if [ $server = ranges ]; then
        python3 "$T/ranges.py" 8791 "$C" > /dev/null 2>&1 &
    else
        python3 -m http.server --bind 127.0.0.1 8791 --directory "$C" > /dev/null 2>&1 &
    fi
    srv=$!
    sleep 1
    echo "== $server"
    docker run --rm --network host -e TVF_MEDIA_SOCK=@tvf-media-test -e SETTLE="${SETTLE:-45000}" \
        ${GST_DEBUG:+-e GST_DEBUG="$GST_DEBUG"} \
        -e URL=http://127.0.0.1:8791/loop.html -v "$Q:/b:ro" -v "$T:/t:ro" -v "$C:/o" tvf-web-qemu sh /t/page.sh
    kill $srv
    cp "$C/mse.log" "$C/loop-$server.log"
    grep '^\[console\]' "$C/mse.log" | sed 's/^\[console\] log //' | head -40
    grep -q 'round 3 ended' "$C/mse.log" && grep -q 'event ended' "$C/mse.log" || bad=1
    grep -q 'back at 1 s after the end' "$C/mse.log" && grep -q 'ended again' "$C/mse.log" || bad=2
done
case $bad in
    0) echo "all rounds played" ;;
    1) echo "WRONG: a loop stopped"; exit 1 ;;
    *) echo "WRONG: the seek after the end did not arrive"; exit 1 ;;
esac
