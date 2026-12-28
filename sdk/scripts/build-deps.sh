#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Cross-builds WebKit's missing dependencies into the writable sysroot copy
# (/work/sysroot, prefix /usr). Runs inside the build container
# (scripts/run.sh sh scripts/build-deps.sh [package ...]), MEDIA=1 adds GStreamer
# for the media build. build/<pkg>.done says what a package was built from: its
# line in sources.lock and a checksum of our patches and the build commands.
# Only what has changed since then is built again; logs in logs/<pkg>.log.
set -e
SDK=/opt/webos-sdk/arm-webos-linux-gnueabi_sdk-buildroot
T=arm-webos-linux-gnueabi
SYSROOT=/work/sysroot
J=${JOBS:-3}
# SDK tools by full path only: $SDK/bin also has host tools (cmake, ...) that need old host libraries
TP=$SDK/bin/$T
# only the cross tools on PATH (configure scripts call $host-objdump etc. by name)
mkdir -p /work/build/toolbin
for t in $SDK/bin/$T-*; do ln -sf "$t" /work/build/toolbin/; done
export PATH=/work/build/toolbin:$PATH
export PKG_CONFIG_SYSROOT_DIR=$SYSROOT
export PKG_CONFIG_LIBDIR=$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig
CFL="-O2 -pipe -D_LARGEFILE_SOURCE -D_LARGEFILE64_SOURCE -D_FILE_OFFSET_BITS=64"
mkdir -p /work/build /work/logs

if [ ! -d $SYSROOT/usr/include ]; then
    echo "Sysroot-Kopie anlegen"
    cp -a $SDK/$T/sysroot $SYSROOT
fi

ver() { awk -v n="$1" '$1 == n { print $2 }' /work/sources.lock; }

unpack() { # name -> sets S (source dir)
    v=$(ver "$1")
    f=$(ls /work/src/"$1-$v".tar.* | head -1)
    S=/work/build/src/$1-$v
    # always unpack again: the tree can be from an interrupted run or have older patches
    rm -rf "$S" /work/build/src/tmp-$1
    mkdir -p /work/build/src/tmp-$1
    tar -xf "$f" -C /work/build/src/tmp-$1
    mv /work/build/src/tmp-$1/* "$S" && rmdir /work/build/src/tmp-$1
    for p in /work/patches/deps/$1-*.patch; do
        if [ -f "$p" ]; then patch -F0 -d "$S" -p1 < "$p"; fi
    done
}

meson_pkg() { # name options...
    n=$1; shift
    unpack "$n"
    B=/work/build/$n
    rm -rf "$B"
    meson setup "$B" "$S" --cross-file /work/cross/meson-cross.ini --prefix=/usr --libdir=lib \
        --buildtype=release -Ddefault_library=shared -Dstrip=false "$@"
    ninja -C "$B" -j "$J"
    DESTDIR=$SYSROOT ninja -C "$B" install
}

cmake_pkg() { # name options...
    n=$1; shift
    unpack "$n"
    B=/work/build/$n
    rm -rf "$B"
    cmake -S "$S" -B "$B" -G Ninja -DCMAKE_TOOLCHAIN_FILE=/work/cross/toolchain.cmake \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR=lib \
        -DBUILD_SHARED_LIBS=ON "$@"
    ninja -C "$B" -j "$J"
    DESTDIR=$SYSROOT ninja -C "$B" install
}

auto_pkg() { # name host options...
    n=$1; host=$2; shift 2
    unpack "$n"
    B=/work/build/$n
    rm -rf "$B" && mkdir -p "$B" && cd "$B"
    CC="$TP-gcc --sysroot=$SYSROOT" CXX="$TP-g++ --sysroot=$SYSROOT" AR=$TP-ar RANLIB=$TP-ranlib STRIP=$TP-strip \
        OBJDUMP=$TP-objdump NM=$TP-nm \
        CFLAGS="$CFL" CXXFLAGS="$CFL" "$S/configure" --host="$host" --build=x86_64-linux-gnu \
        --prefix=/usr --libdir=/usr/lib --disable-static --enable-shared "$@"
    make -j "$J"
    make DESTDIR=$SYSROOT install
    cd /work
}

# what the package $1 is built from (content of its .done file)
stamp() {
    p=$(echo "$1" | tr _ -) # sources.lock has the upstream names
    awk -v n="$p" '$1 == n { print; ok = 1 } END { exit !ok }' /work/sources.lock || {
        echo "$p is missing in sources.lock" >&2; exit 1; }
    {
        for f in /work/patches/deps/$p-*.patch; do if [ -f "$f" ]; then cat "$f"; fi; done
        cat /work/cross/toolchain.cmake /work/cross/meson-cross.ini
        # this script without comments: up to here, then the function of the package
        sed '/^# what the package/,$d' /work/scripts/build-deps.sh
        awk -v n="build_$1()" 'index($0, n) == 1 { on = 1 } on { print } on && /}$/ && (/^}/ || index($0, n) == 1) { exit }' \
            /work/scripts/build-deps.sh
        case "$1" in gst*) sed -n '/^gst_pkg()/,/^}/p' /work/scripts/build-deps.sh ;; esac
    } | sed 's/^ *#.*//; s/ # .*//; /^ *$/d' | sha256sum | sed 's/ .*//; s/^/recipe /'
}

build() {
    n=$1
    want=$(stamp "$n")
    if [ -f /work/build/$n.done ]; then
        [ "$(cat /work/build/$n.done)" = "$want" ] && { echo "== $n is up to date"; return; }
        rm /work/build/$n.done
    fi
    echo "== $n ($(ver "$(echo "$n" | tr _ -)"))"
    t0=$(date +%s)
    set +e
    sh /work/scripts/build-deps.sh --one "$n" > /work/logs/$n.log 2>&1
    rc=$?
    set -e
    if [ $rc -ne 0 ]; then
        echo "ERROR building $n, see logs/$n.log"; tail -25 /work/logs/$n.log; exit 1
    fi
    find $SYSROOT/usr/lib -maxdepth 1 -name '*.la' -delete
    echo "$want" > /work/build/$n.done
    echo "   done in $(( $(date +%s) - t0 )) s"
}

# The SDK has the next six as well, but in versions from the beginning of 2025, and they read data from
# the network: certificates, pictures, fonts, XML, strings of every kind. They take the place of the SDK's
# files, which are removed first, so that neither the compiler nor bundle-sdk.py can find the wrong
# version.
build_openssl() {
    rm -rf $SYSROOT/usr/include/openssl $SYSROOT/usr/lib/libssl.* $SYSROOT/usr/lib/libcrypto.*
    unpack openssl
    B=/work/build/openssl
    rm -rf "$B" && mkdir -p "$B" && cd "$B"
    # with the same features as the SDK's build
    CC="$TP-gcc" AR=$TP-ar RANLIB=$TP-ranlib CFLAGS="--sysroot=$SYSROOT $CFL" LDFLAGS="--sysroot=$SYSROOT" \
        perl "$S/Configure" linux-armv4 --prefix=/usr --libdir=lib --openssldir=/etc/ssl shared \
        no-tests no-docs no-apps no-engine no-ssl3 no-weak-ssl-ciphers
    make -j "$J" build_libs
    make DESTDIR=$SYSROOT install_dev install_runtime_libs
    cd /work
}
build_glib() {
    for f in glib gobject gio gmodule gthread girepository; do rm -f $SYSROOT/usr/lib/lib$f-2.0.*; done
    rm -rf $SYSROOT/usr/include/glib-2.0 $SYSROOT/usr/include/gio-unix-2.0 $SYSROOT/usr/lib/glib-2.0
    P=$SYSROOT/usr/lib/pkgconfig
    rm -f $P/glib-2.0.pc $P/gobject-2.0.pc $P/gthread-2.0.pc $P/gio-2.0.pc $P/gio-unix-2.0.pc $P/gmodule-*.pc
    meson_pkg glib -Dselinux=disabled -Dxattr=false -Dlibmount=disabled -Dman-pages=disabled -Ddtrace=disabled \
        -Dsystemtap=disabled -Dsysprof=disabled -Dtests=false -Dnls=disabled -Dlibelf=disabled \
        -Dintrospection=disabled -Dglib_debug=disabled
    # its tools are programs for the TV; pkg-config is to return only their names, so that the
    # container's own tools are used
    sed -i 's#=${bindir}/#=#' $P/glib-2.0.pc $P/gio-2.0.pc
    for f in gapplication gdbus gio gio-querymodules glib-compile-resources glib-compile-schemas \
        gobject-query gresource gsettings gspawn-helper; do rm -f $SYSROOT/usr/bin/$f; done
}
build_libpng() {
    rm -rf $SYSROOT/usr/include/libpng16 $SYSROOT/usr/lib/libpng*
    auto_pkg libpng $T --disable-tests --disable-tools
}
build_freetype() {
    rm -rf $SYSROOT/usr/include/freetype2 $SYSROOT/usr/lib/libfreetype.*
    # WebKit unpacks WOFF2 fonts itself; bzip2 only occurs in old X11 bitmap fonts
    meson_pkg freetype -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=enabled -Dzlib=system \
        -Dtests=disabled
}
# only what WebKit and GStreamer's DASH demuxer need: the parser with its push mode, the tree and its
# output, and XPath, which WebKit uses to find the key IDs in the header of protected content - no
# schemas, catalogues, HTML or files packed with zlib. (With configure, because the meson files ask git
# for the version, and the container has no git.)
build_libxml2() {
    rm -rf $SYSROOT/usr/include/libxml2 $SYSROOT/usr/lib/libxml2.* $SYSROOT/usr/lib/cmake/libxml2
    # its soname differs from the SDK's, so what uses it has to be built again
    rm -f /work/build/gst_plugins_bad.done
    auto_pkg libxml2 $T --with-minimum --with-push --with-output --with-xpath --with-threads --with-iconv
}
# the amalgamation without its extensions: WebKit only runs its own statements (IndexedDB, storage)
build_sqlite() {
    rm -f $SYSROOT/usr/lib/libsqlite3.* $SYSROOT/usr/include/sqlite3.h $SYSROOT/usr/include/sqlite3ext.h
    unpack sqlite
    # shellcheck disable=SC2086
    $TP-gcc --sysroot=$SYSROOT $CFL -fPIC -shared -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION \
        -Wl,-soname,libsqlite3.so.0 -Wl,-z,defs -o $SYSROOT/usr/lib/libsqlite3.so.0 "$S/sqlite3.c" -lm -lpthread
    ln -s libsqlite3.so.0 $SYSROOT/usr/lib/libsqlite3.so
    cp "$S/sqlite3.h" $SYSROOT/usr/include/
    printf '%s\n' prefix=/usr 'libdir=${prefix}/lib' 'includedir=${prefix}/include' '' 'Name: SQLite' \
        'Description: SQL database engine' "Version: $(ver sqlite)" 'Libs: -L${libdir} -lsqlite3' \
        'Libs.private: -lm -lpthread' 'Cflags: -I${includedir}' > $SYSROOT/usr/lib/pkgconfig/sqlite3.pc
}
build_brotli() { cmake_pkg brotli -DBROTLI_DISABLE_TESTS=ON; }
build_nghttp2() { cmake_pkg nghttp2 -DENABLE_LIB_ONLY=ON -DENABLE_DOC=OFF -DBUILD_STATIC_LIBS=OFF; }
build_libpsl() { meson_pkg libpsl -Druntime=libicu -Dbuiltin=true -Dtests=false -Ddocs=false; }
build_libsoup() {
    meson_pkg libsoup -Dgssapi=disabled -Dntlm=disabled -Dbrotli=enabled -Dtls_check=false -Dintrospection=disabled \
        -Dvapi=disabled -Ddocs=disabled -Dtests=false -Dautobahn=disabled -Dsysprof=disabled -Dpkcs11_tests=disabled
}
build_glib_networking() {
    meson_pkg glib-networking -Dgnutls=disabled -Dopenssl=enabled -Dlibproxy=disabled -Dgnome_proxy=disabled \
        -Dtests=false -Dinstalled_tests=false
}
build_harfbuzz() {
    meson_pkg harfbuzz -Dicu=enabled -Dfreetype=enabled -Dglib=enabled -Dgobject=disabled -Dcairo=disabled \
        -Dchafa=disabled -Dintrospection=disabled -Dtests=disabled -Ddocs=disabled -Dutilities=disabled \
        -Dbenchmark=disabled -Dsubset=disabled -Draster=disabled -Dvector=disabled -Dgpu=disabled \
        -Dpng=disabled -Dzlib=disabled
}
build_libwebp() {
    cmake_pkg libwebp -DWEBP_BUILD_ANIM_UTILS=OFF -DWEBP_BUILD_CWEBP=OFF -DWEBP_BUILD_DWEBP=OFF \
        -DWEBP_BUILD_GIF2WEBP=OFF -DWEBP_BUILD_IMG2WEBP=OFF -DWEBP_BUILD_VWEBP=OFF -DWEBP_BUILD_WEBPINFO=OFF \
        -DWEBP_BUILD_WEBPMUX=OFF -DWEBP_BUILD_EXTRAS=OFF -DWEBP_BUILD_LIBWEBPMUX=ON
}
build_woff2() { cmake_pkg woff2 -DCANONICAL_PREFIXES=ON; }
build_libepoxy() { meson_pkg libepoxy -Degl=yes -Dglx=no -Dx11=false -Dtests=false -Ddocs=false; }
build_libgpg_error() {
    # the header of the lock object has to come from the compiler's output (read with nm), not from
    # the list for known systems; a wrong size aborts at run time with "gpgrt fatal: sizeof lock obj"
    auto_pkg libgpg-error $T --disable-doc --disable-tests --disable-languages \
        --disable-nls --disable-install-gpg-error-config
    grep -q "generated src/lock-obj-pub.native.h using" /work/build/libgpg-error/config.log
}
build_libgcrypt() {
    # configure looks for gpgrt-config only below --prefix (= host /usr) and in PATH
    export GPGRT_CONFIG=$SYSROOT/usr/bin/gpgrt-config
    auto_pkg libgcrypt $T --disable-doc --disable-padlock-support --disable-jent-support
}
build_libtasn1() { auto_pkg libtasn1 $T --disable-doc --disable-valgrind-tests; }

# GStreamer for WebKit's media code (MEDIA=1), the core included. The SDK has
# 1.24.11, whose demuxers and parsers have known vulnerabilities, and modules
# of different versions cannot be mixed. So everything is built here and takes
# the place of the SDK's files in the sysroot: WebKit and the TVF sinks compile
# against it, and bundle-sdk.py takes it from there.
gst_pkg() { # name options... (everything else is off: plugins, tools, tests, docs, introspection, orc)
    n=$1; shift
    meson_pkg "$n" -Dauto_features=disabled "$@"
}
# coreelements (queue, typefind, ...) and gst-launch-1.0 for tests/mse/gst-direct.sh; nothing of
# another version may stay, neither for the compiler nor for the bundle, so the plugins are built
# again after it
build_gstreamer() {
    rm -f /work/build/gst_plugins_*.done $SYSROOT/usr/bin/gst-*-1.0 $SYSROOT/usr/lib/libgst*-1.0.* \
        $SYSROOT/usr/lib/pkgconfig/gstreamer*.pc
    rm -rf $SYSROOT/usr/lib/gstreamer-1.0 $SYSROOT/usr/include/gstreamer-1.0
    gst_pkg gstreamer -Dtools=enabled
}
# appsrc/appsink (WebKit's MSE append pipeline), typefind, playbin3/uridecodebin3/parsebin
build_gst_plugins_base() {
    gst_pkg gst-plugins-base -Dapp=enabled -Dtypefind=enabled -Dplayback=enabled
}
# qtdemux (MP4/fMP4), aacparse/ac3parse/mpegaudioparse, matroskademux (WebM), id3demux (HLS with
# packed audio)
build_gst_plugins_good() {
    gst_pkg gst-plugins-good -Disomp4=enabled -Daudioparsers=enabled -Dmatroska=enabled -Did3demux=enabled
}
# h264parse/h265parse (parsebin in WebKit's playback pipeline), tsdemux (HLS with TS segments),
# dashdemux/hlsdemux for DASH and HLS straight in <video> (HbbTV pages set an MPD as src; WebKit
# enables these with WEBKIT_GST_ENABLE_DASH/HLS_SUPPORT and keeps the adaptivedemux2 ones at rank
# NONE - these fetch segments through WebKit's own source, i.e. WebKit's network process with its
# proxy and cookies; AES-128 HLS with OpenSSL), webvttenc/srtenc
# (subenc: WebKit's text combiner and MSE text tracks convert subtitles to WebVTT;
# closedcaption/CEA-608 would need pangocairo, which the SDK lacks)
build_gst_plugins_bad() {
    gst_pkg gst-plugins-bad -Dvideoparsers=enabled -Dsubenc=enabled -Dmpegtsdemux=enabled -Ddash=enabled \
        -Dhls=enabled -Dhls-crypto=openssl
}

# one package in its own shell, so that set -e stops at the first failing step
if [ "$1" = "--one" ]; then
    "build_$2"
    exit 0
fi

if [ $# -eq 0 ]; then
    set -- openssl glib libpng freetype libxml2 sqlite brotli nghttp2 libpsl libsoup glib_networking \
        harfbuzz libwebp woff2 libepoxy libgpg_error libgcrypt libtasn1
    [ "${MEDIA:-0}" != 1 ] || set -- "$@" gstreamer gst_plugins_base gst_plugins_good gst_plugins_bad
fi
for p in "$@"; do build "$p"; done
echo "all dependencies are up to date"
