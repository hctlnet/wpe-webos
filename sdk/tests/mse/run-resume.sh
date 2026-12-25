#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Pause and resume under qemu, from the host, with a decoder that has already taken all the data
# that the page has loaded (TVF tools/webmedia-test, AHEAD_MS):
#   sh tests/mse/make-content.sh        # once
#   in TVF:  sh tools/webmedia-test/build.sh && AHEAD_MS=60000 build/webmedia-test/webmedia-test 120 > /tmp/wm.log 2>&1 &
#   here:    sh tests/mse/run-resume.sh [BUNDLE]
# Expected: "the time moves on after ..." well below one second (more in the emulator), then
# "event ended" at 10 s. "the time stands still": the state change waits for data that the page
# only loads when the time moves on.
set -e
H=$(cd "$(dirname "$0")/../.." && pwd)
. "$H/tests/expect.sh"
T=$H/tests/mse
C=$H/out/mse
B=${1:-$H/out/tvf-web-sdk-media-armhf}
Q=$H/out/tvf-web-sdk-media-qemu
[ -f "$C/dash/seg-0-5.m4s" ] || { echo "test content missing: sh tests/mse/make-content.sh"; exit 1; }
[ -x "$B/bin/tvf-web" ] || { echo "no bundle in $B"; exit 1; }
rm -rf "$Q" && cp -a "$B" "$Q" && rm -f "$Q/lib/libstdc++.so.6" "$Q/lib/libgcc_s.so.1"
cp "$T/resume.html" "$C/"
python3 -m http.server --bind 127.0.0.1 8791 --directory "$C" > /dev/null 2>&1 &
srv=$!
trap 'kill $srv 2>/dev/null' EXIT
sleep 1
docker run --rm --network host -e TVF_MEDIA_SOCK=@tvf-media-test -e SETTLE="${SETTLE:-35000}" \
    ${GST_DEBUG:+-e GST_DEBUG="$GST_DEBUG"} \
    -e URL=http://127.0.0.1:8791/resume.html -v "$Q:/b:ro" -v "$T:/t:ro" -v "$C:/o" tvf-web-qemu sh /t/page.sh
grep '^\[console\]' "$C/mse.log" | sed 's/^\[console\] log //' | head -40
expect "$C/mse.log" '[resume] the time moves on after' '[resume] event ended t=10'
