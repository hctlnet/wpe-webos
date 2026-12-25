#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# tvf-web against the SDK-built WebKit: stage/, with MEDIA=1 stage-media/.
# In the build container: scripts/run.sh sh scripts/build-helper.sh
set -e
SDK=/opt/webos-sdk/arm-webos-linux-gnueabi_sdk-buildroot
TP=$SDK/bin/arm-webos-linux-gnueabi
SYSROOT=/work/sysroot
W=/work/stage
[ "${MEDIA:-0}" != 1 ] || W=/work/stage-media
[ -d "$W/usr/include/wpe-webkit-2.0" ] || { echo "no WebKit in $W (scripts/build-webkit.sh)"; exit 1; }
export PKG_CONFIG_SYSROOT_DIR=$SYSROOT
export PKG_CONFIG_LIBDIR=$W/usr/lib/pkgconfig:$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig
PKGS="wpe-webkit-2.0 wpe-platform-2.0 wpe-platform-headless-2.0 libsoup-3.0 zlib"
# pkg-config puts the sysroot in front of every path, but WebKit's own files are in its stage
FLAGS=$(pkg-config --cflags --libs $PKGS | sed "s|$SYSROOT/usr/include/wpe-|$W/usr/include/wpe-|g")
mkdir -p /work/build/helper
H=/work/helper-src
# shellcheck disable=SC2086
$TP-gcc --sysroot=$SYSROOT -O2 -g0 -Wall -Wextra -Wno-unused-parameter -Wno-format-truncation \
    -o /work/build/helper/tvf-web $H/tvf-web.c $H/cJSON.c "-L$W/usr/lib" $FLAGS -ldl \
    "-Wl,-rpath-link,$W/usr/lib:/work/stage-ocdm/usr/lib:$SYSROOT/usr/lib" \
    -Wl,--export-dynamic-symbol=execve -Wl,--export-dynamic-symbol=posix_spawn \
    -Wl,--export-dynamic-symbol=posix_spawnp -Wl,--disable-new-dtags '-Wl,-rpath,$ORIGIN/../lib'
$TP-strip /work/build/helper/tvf-web
ls -l /work/build/helper/tvf-web
