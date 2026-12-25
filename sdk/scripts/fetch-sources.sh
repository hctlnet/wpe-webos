#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Download all pinned sources into src/ and verify them against sources.lock.
# A "-" checksum is filled in on first download (trust on first use) - the
# lock file then pins it for every later run. A file gets its name only when it
# is complete and its checksum is right, so what an interrupted download leaves
# behind is never used. Safe to run at any time.
set -e
cd "$(dirname "$0")/.."
mkdir -p src
tmp=$(mktemp)
trap 'rm -f "$tmp" src/*.part' EXIT
sum() { sha256sum "$1" | cut -d' ' -f1; }
while read -r name ver url want; do
    case "$name" in ''|'#'*) echo "$name $ver $url $want" >> "$tmp"; continue ;; esac
    f="src/$name-$ver.$(echo "$url" | sed -E 's/.*\.(tar\.(xz|gz|bz2))$/\1/')"
    if [ -f "$f" ] && [ "$want" != - ] && [ "$(sum "$f")" != "$want" ]; then
        echo "$f is damaged, fetching it again"
        rm "$f"
    fi
    if [ ! -f "$f" ]; then
        nice -n 19 curl -sfL --retry 3 -o "$f.part" "$url" || { echo "CANNOT FETCH $url" >&2; exit 1; }
        have=$(sum "$f.part")
        [ "$want" = - ] || [ "$want" = "$have" ] || { echo "WRONG CHECKSUM: $url has $have" >&2; exit 1; }
        mv "$f.part" "$f"
    fi
    [ "$want" != - ] || { want=$(sum "$f"); echo "pinned: $name $ver $want"; }
    echo "$name $ver $url $want" >> "$tmp"
done < sources.lock
cmp -s "$tmp" sources.lock || cat "$tmp" > sources.lock
echo "all sources verified"
