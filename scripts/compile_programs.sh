#!/bin/bash
#
# unifi-lite: compile the video server, the video grabber and the ONVIF server
# for the y203c. Writes out/programs, which build_unifi.sh puts in the image.
#
# Usage: scripts/compile_programs.sh <inputs folder>
#   <inputs folder> holds debs/ and src/ with the files listed in
#   scripts/build-inputs.sha256 (nothing is downloaded):
#   - debs: the arm-linux-gnueabihf compiler of Ubuntu 14.04, from
#     archive.ubuntu.com. gcc 4.8 and glibc 2.19, like the camera's own
#     programs. It is unpacked in a temporary folder, not installed.
#   - src: live555, fdk-aac, onvif_simple_server, libtomcrypt, zlib, json-c

set -e

die() { echo "ERROR: $*" >&2; exit 1; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
IN=$(cd "${1:?usage: $0 <inputs folder>}" && pwd)
OUT=$ROOT/out/programs
P=arm-linux-gnueabihf
J=-j$(nproc)

(cd "$IN" && sha256sum -c --quiet "$ROOT/scripts/build-inputs.sha256") || die "the inputs are not the expected files"
for T in autoreconf libtoolize cmake make patch dpkg-deb; do
    command -v $T > /dev/null || die "$T is not installed"
done

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
mkdir -p "$ROOT/out" "$W/tc" "$W/bin"
LOG=$ROOT/out/programs.log
: > "$LOG"
run() { "$@" >> "$LOG" 2>&1 || { tail -30 "$LOG"; die "failed: $*"; }; }

echo "=== Unpacking the compiler"
for D in "$IN"/debs/*.deb; do dpkg-deb -x "$D" "$W/tc"; done
T=$W/tc/usr
sed -i "s|/usr/$P/lib/||g" "$T/$P/lib/libc.so" "$T/$P/lib/libpthread.so"
wrap() {
    printf '#!/bin/sh\nexport LD_LIBRARY_PATH=%s:%s\nexport COMPILER_PATH=%s\nexec %s "$@"\n' \
        "$T/lib/x86_64-linux-gnu" "$T/x86_64-linux-gnu/$P/lib" "$T/$P/bin" "$2" > "$W/bin/$P-$1"
    chmod 755 "$W/bin/$P-$1"
}
LIBS="-B$T/$P/lib -L$T/$P/lib -Wl,-rpath-link,$T/$P/lib"
CXXI=$T/$P/include/c++/4.8.2
wrap gcc "$T/bin/$P-gcc-4.8 -idirafter $T/$P/include $LIBS"
wrap g++ "$T/bin/$P-g++-4.8 -isystem $CXXI -isystem $CXXI/$P -isystem $CXXI/backward -idirafter $T/$P/include $LIBS"
for B in ar as ld strip ranlib nm objdump objcopy readelf; do wrap $B "$T/bin/$P-$B"; done
export PATH=$W/bin:$PATH    # the compile scripts add /opt/yi/... after this

echo "=== Compiling the video grabber"
cp -r "$ROOT/src/h264grabber" "$W/grab"
run bash "$W/grab/compile.h264grabber"

echo "=== Compiling the video server"
cp -r "$ROOT/src/rRTSPServer" "$W/rtsp"
cp "$IN/src/live.2026.01.12.tar.gz" "$W/rtsp/"
cp "$IN/src/fdk-aac-2.0.1.tar.gz" "$W/rtsp/v2.0.1.tar.gz"
run bash "$W/rtsp/init.rRTSPServer"
[ -d "$W/rtsp/live/src" ] && ! find "$W/rtsp/live" -name '*.rej' | grep -q . || die "a live555 patch did not apply"
# Only the libraries are needed, not the live555 example programs. The Ubuntu
# compiler drops libraries named before the objects, unlike the Linaro one.
sed -i '/cd $(TESTPROGS_DIR)/d; /cd $(MEDIA_SERVER_DIR)/d; /cd $(PROXY_SERVER_DIR)/d' "$W/rtsp/live/Makefile"
sed -i 's/LDFLAGS="-L/LDFLAGS="-Wl,--no-as-needed -L/; s/^make || exit 1$/make '"$J"' || exit 1/' "$W/rtsp/compile.rRTSPServer"
sed -i 's/^all: livemedia rRTSPServer/all:\n\t$(MAKE) livemedia\n\t$(MAKE) rRTSPServer/' "$W/rtsp/live/Makefile"
(cd "$W/rtsp" && run bash ./compile.rRTSPServer)    # it uses the current folder

echo "=== Compiling the ONVIF server"
O=$W/onvif
cp -r "$ROOT/src/onvif_simple_server" "$O"
rm -rf "$O/onvif_simple_server"
tar xzf "$IN/src/onvif_simple_server-fc8ef77.tar.gz" -C "$O"
for A in crypt-1.18.2.tar.xz zlib-1.3.2.tar.gz json-c-0.18.tar.gz; do tar xf "$IN/src/$A" -C "$O"; done
for L in libtomcrypt-1.18.2:libtomcrypt zlib-1.3.2:zlib json-c-0.18:json-c; do
    ln -sfn "${L%%:*}" "$O/${L##*:}"
    ln -sfn "../../${L%%:*}" "$O/onvif_simple_server/extras/${L##*:}"
done
mkdir -p "$O/json-c/build"
for F in path unifi-lite makefile; do
    (cd "$O/onvif_simple_server" && run patch -p1 -i "../$F.patch")
done
sed -i '/CMAKE_SYSROOT/d; /FIND_ROOT_PATH_MODE/d' "$O/$P-toolchain.cmake"
run bash "$O/compile.onvif_simple_server"

rm -rf "$OUT"
mkdir -p "$OUT/bin" "$OUT/etc" "$OUT/www"
cp "$W/grab/_install/bin/h264grabber" "$W/rtsp/_install/bin/rRTSPServer" \
   "$O/_install/bin/onvif_notify_server" "$O/_install/bin/wsd_simple_server" "$OUT/bin/"
cp -r "$O/_install/etc/." "$OUT/etc/"
cp -a "$O/_install/www/onvif" "$OUT/www/"

# Nothing newer than the camera's glibc 2.19 / gcc 4.8 may be needed
for F in "$OUT"/bin/* "$OUT/www/onvif/onvif_simple_server"; do
    $P-readelf -Ws "$F" | grep -oE '@GLIBC_[0-9.]+' | sort -Vu | tail -1 | grep -qE '@GLIBC_2\.([0-9]|1[0-9])$' \
        || die "$F needs a newer glibc than the camera has"
done
echo "=== Built out/programs:"
(cd "$OUT" && sha256sum bin/* www/onvif/onvif_simple_server)
