#!/bin/bash
#
# unifi-lite: build the UniFi-Lite firmware package for the Yi 1080p Home
# y203c (MStar). Most programs come from the official yi-hack-MStar release;
# this repository adds the changed scripts, settings and web interface, and
# the video and ONVIF servers made by scripts/compile_programs.sh (run it first).
#
# Usage: scripts/build_unifi.sh <official release folder>
#   <official release folder> holds sys_y203c and home_y203c, unpacked from
#   the official y203c_0.5.8.tgz.
#
# Needs root (file owners in the image), mkfs.jffs2, jefferson, 7z,
# yui-compressor and xmllint.
#
# Output:
#   out/y203c/                  sys_y203c, home_y203c, unifi-lite_y203c.txt
#   out/y203c_<version>.tgz     the same three files
#   <version> = $(cat VERSION)-unifi-<git short hash>
#
# sys_y203c is the official file, byte for byte. In home_y203c only the
# yi-hack folder changes; the Yi programs in it are not touched.

set -e

MODEL=y203c
HOME_MAX=12779520       # size of the HOME flash partition
HOME_FREE=1048576       # room to leave for settings
# The official files this build was checked with
SYS_SHA=d1d299d0e54cac4526cd1c66a08bd93431eb0ee990f2626df4f4f61415d9b018
HOME_SHA=dfe0f3279fceae3ab9837a7ad7c16f3954cf2ac8de79a45403009dbe2554c2f5

ROOT=$(cd "$(dirname "$0")/.." && pwd)
REL=${1:-$RELEASE_DIR}

die() { echo "ERROR: $*" >&2; exit 1; }

[ -f "$REL/sys_$MODEL" ] && [ -f "$REL/home_$MODEL" ] || die "usage: $0 <folder with the official sys_$MODEL and home_$MODEL>"
[ "$(id -u)" = 0 ] || die "run as root"
for T in mkfs.jffs2 jefferson 7z yui-compressor xmllint; do
    command -v $T >/dev/null || die "$T is not installed"
done
PROG=$ROOT/out/programs
for F in bin/{h264grabber,rRTSPServer,onvif_notify_server,wsd_simple_server} www/onvif/onvif_simple_server; do
    [ -s "$PROG/$F" ] || die "out/programs/$F is missing: run scripts/compile_programs.sh first"
done
REL=$(cd "$REL" && pwd)
echo "$SYS_SHA  $REL/sys_$MODEL" | sha256sum -c --quiet || die "sys_$MODEL is not the official 0.5.8 file"
echo "$HOME_SHA  $REL/home_$MODEL" | sha256sum -c --quiet || die "home_$MODEL is not the official 0.5.8 file"

cd "$ROOT"
VERSION="$(cat VERSION)-unifi-$(git rev-parse --short HEAD)"
if [ -n "$(git status --porcelain -- src scripts VERSION)" ]; then
    VERSION="$VERSION-dirty"
    echo "WARNING: uncommitted changes, the version is marked -dirty" >&2
fi

echo "=== Compiling the web interface"
mkdir -p out
rm -rf src/www/_install
sh src/www/compile.www > "$ROOT/out/www.log" 2>&1 || { cat "$ROOT/out/www.log"; exit 1; }

OUT=$ROOT/out
PKG=$OUT/$MODEL
SRC=src/static/static/home/yi-hack
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
rm -rf "$PKG"
mkdir -p "$PKG"

echo "=== Unpacking the official home image"
jefferson -d "$WORK/home" "$REL/home_$MODEL" > /dev/null
H=$WORK/home/yi-hack
[ -f "$H/model_suffix" ] || die "unexpected content of home_$MODEL"

echo "=== Applying UniFi-Lite"
rm -rf "$H/script"
cp -r "$SRC/script" "$H/script"

# Programs of removed features
for F in avimake h264grabber2 minimp4_yi mosquitto_pub mosquitto_sub mqtt-config \
         mqttv4 pcmvol proxychains4 rtsp_server_yi; do
    rm "$H/bin/$F"
done
rm "$H/sbin/mdnsd" "$H/sbin/pure-ftpd" "$H/lib/libmosquitto.so.1" "$H/lib/libproxychains4.so"

# Settings. No hostname: system.sh makes one from the MAC address
rm -rf "$H"/etc/{mqtt,mqtt_advertise.conf,mqttv4.conf,ptz_presets.conf,proxychains.conf,proxychains.conf.template,defaults.7z,hostname}
cp "$SRC/etc/system.conf" "$SRC/etc/camera.conf" "$SRC/etc/passwd" "$H/etc/"
chmod 644 "$H"/etc/*.conf "$H/etc/passwd"
(cd "$H/etc" && 7z a -bd defaults.7z system.conf camera.conf passwd > /dev/null)

# Compiled UniFi-Lite programs: video grabber, video server, ONVIF server
rm -rf "$H/www/onvif" "$H/etc/onvif_notify_server" "$H/etc/wsd_simple_server"
cp "$PROG"/bin/* "$H/bin/"
cp -r "$PROG"/etc/* "$H/etc/"
cp -a "$PROG/www/onvif" "$H/www/"
chmod 755 "$H"/bin/{h264grabber,rRTSPServer,onvif_notify_server,wsd_simple_server} "$H/www/onvif/onvif_simple_server"

# Web interface (the record link stays from the release)
rm -rf "$H"/www/{cgi-bin,css,img,js,pages,index.html,index.html.gz}
cp -r src/www/_install/www/{cgi-bin,css,img,js,pages,index.html.gz} "$H/www/"

# The release programs pause 500 ms after every message, so their queue fills
# up and motion start/stop messages are lost (motion stuck on or missed). The
# source here is fixed too, but these two still come from the release: change the
# one constant (two Thumb instructions) in the binary, and stop if it is not found exactly once.
patch_pause() {
    python3 -I - "$1" <<'EOF'
import sys
p = sys.argv[1]
d = open(p, "rb").read()
# movw r0, #0xa120 ; movt r0, #7      (500000)
old = bytes.fromhex("4af22010c0f20700")
# movw r0, #0x03e8 ; movt r0, #0      (1000)
new = bytes.fromhex("40f2e830c0f20000")
if d.count(old) != 1 or d.find(old) % 2:
    sys.exit("ERROR: %s: pause constant not found exactly once" % p)
open(p, "wb").write(d.replace(old, new))
EOF
}
patch_pause "$H/bin/ipc2file"
patch_pause "$H/bin/ipc_read"

printf "%s\n" "$VERSION" > "$H/version"
touch "$H/.fw_upgrade_in_progress"
find "$H/script" "$H/www/cgi-bin" -type d -exec chmod 755 {} +
find "$H/script" "$H/www/cgi-bin" -type f -exec chmod 755 {} +
chown -R -h 0:0 "$H"

echo "=== Making the home image"
mkfs.jffs2 -l -e 0x10000 -r "$WORK/home" -o "$PKG/home_$MODEL"
cp "$REL/sys_$MODEL" "$PKG/"
SIZE=$(stat -c %s "$PKG/home_$MODEL")
[ $((SIZE + HOME_FREE)) -le $HOME_MAX ] || die "home_$MODEL is too big: $SIZE bytes"

{
    echo "model=$MODEL"
    echo "version=$VERSION"
    echo "sys_md5=$(md5sum < "$PKG/sys_$MODEL" | cut -d ' ' -f1)"
    echo "home_md5=$(md5sum < "$PKG/home_$MODEL" | cut -d ' ' -f1)"
} > "$PKG/unifi-lite_$MODEL.txt"

chmod 644 "$PKG"/*
TGZ=$OUT/${MODEL}_${VERSION}.tgz
rm -f "$TGZ"
tar --owner=0 --group=0 --numeric-owner --sort=name -C "$PKG" -czf "$TGZ" \
    "unifi-lite_$MODEL.txt" "sys_$MODEL" "home_$MODEL"

echo "=== Built $TGZ ($(stat -c %s "$TGZ") bytes, home image $SIZE of $HOME_MAX)"
echo "$TGZ" > "$OUT/last_build"
