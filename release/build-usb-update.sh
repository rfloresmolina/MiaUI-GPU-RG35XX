#!/bin/sh
# Builds the two Updater paks for testing this branch on a console running
# official MiaUI ($BASE, 3.0.0 unless set):
#   "Actualizar MiaUI USB.pak"  installs the branch (minui, minarch, usbhostd, WiFi,
#                               USB Diag; HDMI too when ELF_DIR has libmsettings.so)
#   "Volver a MiaUI $BASE.pak"  puts the official files back and removes the new ones
#
#   [BASE=3.0.0] build-usb-update.sh ELF_DIR ROOTFS OUT_DIR
# ELF_DIR: minui.elf, minarch.elf (and libmsettings.so, modules/*.ko) built from this branch
#          against the same image (cross-build.sh).
# ROOTFS:  the rootfs (partition 2) of miau_rg35xx_v$BASE-PUBLIC-RELEASE-*.img, extracted.
set -e
ELF=$1; ORIG=$2; OUT=$3
BASE=${BASE:-3.0.0}
HERE=$(cd "$(dirname "$0")" && pwd); REPO=$(dirname "$HERE"); SK=$REPO/skeleton
[ -f "$ORIG/opt/minui/bin/minui.elf" ] || { echo "$ORIG: not an extracted MiaUI rootfs" >&2; exit 1; }
mkdir -p "$OUT"; T=$(mktemp -d)
printf 'MIAUI-%s-usbhost\n%s-usb-%s\n' "$(date +%Y%m%d)" "$BASE" "$(git -C "$REPO" rev-parse --short HEAD)" > $T/version.txt
DIAG="/userdata/Tools/USB Diag.pak"
f() { printf ' {"src": "%s", "p": "%s", "m": %s, "u": %s, "g": %s},\n' "$1" "$2" "$3" "$4" "$5"; }
# the new files, and how the revert treats each: put the image's back, or delete
{
	f "$ELF/minui.elf"   /opt/minui/bin/minui.elf   511 1000 100
	f "$ELF/minarch.elf" /opt/minui/bin/minarch.elf 511 1000 100
	f "$T/version.txt"   /opt/minui/version.txt     438 1000 100
	f "$SK/SYSTEM/usr/sbin/usbhostd.sh"    /usr/sbin/usbhostd.sh    493 0 0
	f "$SK/SYSTEM/usr/sbin/usbnet.sh"      /usr/sbin/usbnet.sh      493 0 0
	f "$SK/SYSTEM/usr/sbin/wpa_supplicant" /usr/sbin/wpa_supplicant 493 0 0
	f "$SK/SYSTEM/usr/sbin/wpa_cli"        /usr/sbin/wpa_cli        493 0 0
	f "$SK/SYSTEM/etc/init.d/S09usbhost"   /etc/init.d/S09usbhost   493 0 0
	if [ -f "$ELF/libmsettings.so" ]; then
		f "$ELF/libmsettings.so"           /lib/libmsettings.so     493 0 0
		f "$SK/SYSTEM/usr/bin/hdmid.sh"    /usr/bin/hdmid.sh        493 0 0
		f "$SK/SYSTEM/etc/init.d/S08hdmi"  /etc/init.d/S08hdmi      493 0 0
	fi
	f "$SK/ROMS/Tools/USB Diag.pak/launch.sh" "$DIAG/launch.sh" 493 1000 100
	# the drivers the image lacks (MiaUI 3 builds them as modules): ELF_DIR/modules/*.ko,
	# built with the image's kernel (.github/workflows/paks-consola.yml); usbhostd finds them here
	for k in "$ELF"/modules/*.ko; do
		[ -f "$k" ] && f "$k" "/lib/modules/3.10.37/${k##*/}" 420 0 0 || :
	done
} > $T/files
{ echo '{"files": ['; sed '$ s/,$//' $T/files; echo '],'
  printf ' "dirs": [{"p": "%s", "m": 511, "u": 1000, "g": 100}]}\n' "$DIAG"; } > $T/install.json
# revert: what the image has comes back; the rest goes
: > $T/back; : > $T/gone
sed -n 's/.*"p": "\([^"]*\)", "m": \([0-9]*\), "u": \([0-9]*\), "g": \([0-9]*\).*/\1|\2|\3|\4/p' $T/files |
while IFS='|' read -r p m u g; do
	case $p in /userdata/*) echo "\"$p\"" >> $T/gone; continue;; esac
	o=$ORIG$p
	if [ -f "$o" ]; then f "$o" "$p" "$m" "$u" "$g" >> $T/back; else echo "\"$p\"" >> $T/gone; fi
done
{ echo '{"files": ['; sed '$ s/,$//' $T/back; echo '],'
  echo " \"delete\": [$(paste -sd, $T/gone)],"
  printf ' "rmdir": ["%s"]}\n' "$DIAG"; } > $T/revert.json
python3 -c 'import json,sys; [json.load(open(a)) for a in sys.argv[1:]]' $T/install.json $T/revert.json
python3 "$HERE/make_update.py" "$OUT/Actualizar MiaUI USB.pak" "$BASE-usb" "$BASE" $T/install.json
python3 "$HERE/make_update.py" "$OUT/Volver a MiaUI $BASE.pak" "$BASE" "$BASE-usb" $T/revert.json
rm -rf $T
