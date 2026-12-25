#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Build on a faster machine (WSL2 + Docker, e.g. a Windows PC in the LAN): packs what the build
# needs, serves it in the LAN with a random token and receives the bundle back.
#   sh wsl/pack.sh full     first time: work tree with sources and sysroot, webOS SDK, build image
#   sh wsl/pack.sh update   later: the repo's files (incl. uncommitted changes); sources and
#                           dependencies that have changed are fetched and built over there
# Prints the one command for the build machine (in WSL), then serves until Ctrl-C. Bundle and
# logs arrive in out/wsl/upload. WSL_HOST_IP / WSL_PORT override address and port; the SDK is
# taken from WEBOS_SDK_HOST (default /opt/webos-sdk/...). The TV libraries (fromtv/) and the
# SDK go to the build machine only - never anywhere else.
set -e
S=$(cd "$(dirname "$0")/.." && pwd)
R=$(dirname "$S")
MODE=${1:-update}
IP=${WSL_HOST_IP:-$(hostname -I | cut -d' ' -f1)}
PORT=${WSL_PORT:-8799}
TOKEN=$(python3 -c 'import secrets; print(secrets.token_hex(8))')
SDK=${WEBOS_SDK_HOST:-/opt/webos-sdk/arm-webos-linux-gnueabi_sdk-buildroot}
O=$S/out/wsl
Z=$(command -v pigz || echo gzip)
mkdir -p "$O/serve" "$O/upload" "$O/top"
sub() { sed -e "s|@SRC@|http://$IP:$PORT/$TOKEN|g" "$S/wsl/$1.in"; }
sub setup-wsl.sh > "$O/serve/setup-wsl.sh"
sub update-wsl.sh > "$O/serve/update-wsl.sh"
sub wsl-build.sh > "$O/top/wsl-build.sh"
sub LIESMICH.md > "$O/top/LIESMICH.md"
cp "$O/top/LIESMICH.md" "$O/serve/"

# work tree: the repo's files (tracked and new ones, not the ignored build output) ...
cd "$R"
git ls-files -co --exclude-standard | while read -r f; do [ -e "$f" ] && echo "$f"; done > "$O/files.txt"
if [ "$MODE" = full ]; then
    sh "$S/scripts/fetch-sources.sh"
    # ... plus what the build needs from outside the repo: sources (not the unpacked WebKit tree,
    # mkpatch.sh's reference - tar -xf src/wpewebkit-*.tar.xz -C src), sysroot with the built
    # dependencies, TV libraries, patchwork, build markers, tvf-web, data files for bundle-sdk.py
    { awk 'NF == 4 && !/^#/ { print "sdk/src/" $1 "-" $2 ".tar." }' sdk/sources.lock |
          while read -r f; do ls "$f"*; done
      echo sdk/sysroot; echo sdk/fromtv; echo sdk/patchwork; echo sdk/build/helper/tvf-web
      ls -d sdk/build/*.done
      echo out/tvf-web-armhf/etc; echo out/tvf-web-armhf/share/fonts; echo out/tvf-web-armhf/share/X11
    } >> "$O/files.txt"
    A=wpe-webos.tar
else
    A=wpe-webos-update.tar
fi
rm -f "$O/serve/wpe-webos-update.tar.gz"
# an archive gets its name only when it is complete: an interrupted run would
# otherwise leave half of the SDK behind for the next one
save() { mv "$O/$1.part" "$O/serve/$1"; }
nice -n 19 tar -cf "$O/$A" --transform 's|^|wpe-webos/|S' -T "$O/files.txt"
tar -rf "$O/$A" -C "$O/top" wsl-build.sh LIESMICH.md
nice -n 19 $Z -f "$O/$A" && mv "$O/$A.gz" "$O/serve/"
if [ "$MODE" = full ]; then
    # SDK and build image change rarely: reused when already packed
    if [ ! -f "$O/serve/webos-sdk.tar.gz" ]; then
        nice -n 19 tar -cf "$O/webos-sdk.tar" -C "$(dirname "$SDK")" "$(basename "$SDK")"
        nice -n 19 $Z -c "$O/webos-sdk.tar" > "$O/webos-sdk.tar.gz.part"
        rm "$O/webos-sdk.tar"
        save webos-sdk.tar.gz
    fi
    if [ ! -f "$O/serve/image-sdkbuild.tar.gz" ]; then
        docker save -o "$O/image-sdkbuild.tar" tvf-web-sdkbuild:latest
        nice -n 19 $Z -c "$O/image-sdkbuild.tar" > "$O/image-sdkbuild.tar.gz.part"
        rm "$O/image-sdkbuild.tar"
        save image-sdkbuild.tar.gz
    fi
    CMD=setup-wsl.sh
else
    CMD=update-wsl.sh
fi
ls -la "$O/serve"
echo
echo "Auf dem Bau-Rechner in WSL:"
echo "  curl -fsSO http://$IP:$PORT/$TOKEN/$CMD && sh $CMD"
echo "Ergebnis kommt nach $O/upload (Dienst mit Ctrl-C beenden)"
exec python3 -I "$S/wsl/serve.py" "$IP" "$PORT" "$TOKEN" "$O/serve" "$O/upload"
