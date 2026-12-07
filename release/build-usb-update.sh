#!/bin/sh
# Builds the two Updater paks for testing the USB host branch on a console
# running MiaUI 2.1.0:
#   "Actualizar MiaUI USB.pak"  installs the branch (minui, minarch, usbhostd, WiFi, USB Diag)
#   "Volver a MiaUI 2.1.0.pak"  puts the 2.1.0 files back and removes the new ones
#
#   build-usb-update.sh ELF_DIR ROOTFS_2_1_0 OUT_DIR
# ELF_DIR: minui.elf and minarch.elf built from this branch.
# ROOTFS_2_1_0: the rootfs (partition 2) of miau_rg35xx_v2.1.0-PUBLIC-RELEASE-*.img, extracted.
set -e
ELF=$1; ORIG=$2; OUT=$3
HERE=$(cd "$(dirname "$0")" && pwd); REPO=$(dirname "$HERE"); SK=$REPO/skeleton
mkdir -p "$OUT"; T=$(mktemp -d)
printf 'MIAUI-%s-usbhost\n2.1.0-usb-%s\n' "$(date +%Y%m%d)" "$(git -C "$REPO" rev-parse --short HEAD)" > $T/version.txt
DIAG="/userdata/Tools/USB Diag.pak"
cat > $T/install.json <<J
{"files": [
 {"src": "$ELF/minui.elf",   "p": "/opt/minui/bin/minui.elf",   "m": 511, "u": 1000, "g": 100},
 {"src": "$ELF/minarch.elf", "p": "/opt/minui/bin/minarch.elf", "m": 511, "u": 1000, "g": 100},
 {"src": "$T/version.txt",   "p": "/opt/minui/version.txt",     "m": 438, "u": 1000, "g": 100},
 {"src": "$SK/SYSTEM/usr/sbin/usbhostd.sh",    "p": "/usr/sbin/usbhostd.sh",    "m": 493, "u": 0, "g": 0},
 {"src": "$SK/SYSTEM/usr/sbin/usbnet.sh",      "p": "/usr/sbin/usbnet.sh",      "m": 493, "u": 0, "g": 0},
 {"src": "$SK/SYSTEM/usr/sbin/wpa_supplicant", "p": "/usr/sbin/wpa_supplicant", "m": 493, "u": 0, "g": 0},
 {"src": "$SK/SYSTEM/usr/sbin/wpa_cli",        "p": "/usr/sbin/wpa_cli",        "m": 493, "u": 0, "g": 0},
 {"src": "$SK/SYSTEM/etc/init.d/S09usbhost",   "p": "/etc/init.d/S09usbhost",   "m": 493, "u": 0, "g": 0},
 {"src": "$SK/ROMS/Tools/USB Diag.pak/launch.sh", "p": "$DIAG/launch.sh", "m": 493, "u": 1000, "g": 100}],
 "dirs": [{"p": "$DIAG", "m": 511, "u": 1000, "g": 100}]}
J
cat > $T/revert.json <<J
{"files": [
 {"src": "$ORIG/opt/minui/bin/minui.elf",   "p": "/opt/minui/bin/minui.elf",   "m": 511, "u": 1000, "g": 100},
 {"src": "$ORIG/opt/minui/bin/minarch.elf", "p": "/opt/minui/bin/minarch.elf", "m": 511, "u": 1000, "g": 100},
 {"src": "$ORIG/opt/minui/version.txt",     "p": "/opt/minui/version.txt",     "m": 438, "u": 1000, "g": 100},
 {"src": "$ORIG/usr/sbin/usbnet.sh",      "p": "/usr/sbin/usbnet.sh",      "m": 493, "u": 0, "g": 0},
 {"src": "$ORIG/usr/sbin/wpa_supplicant", "p": "/usr/sbin/wpa_supplicant", "m": 493, "u": 0, "g": 0},
 {"src": "$ORIG/usr/sbin/wpa_cli",        "p": "/usr/sbin/wpa_cli",        "m": 493, "u": 0, "g": 0}],
 "delete": ["/etc/init.d/S09usbhost", "/usr/sbin/usbhostd.sh", "$DIAG/launch.sh"],
 "rmdir": ["$DIAG"]}
J
python3 "$HERE/make_update.py" "$OUT/Actualizar MiaUI USB.pak" 2.1.0-usb 2.1.0 $T/install.json
python3 "$HERE/make_update.py" "$OUT/Volver a MiaUI 2.1.0.pak" 2.1.0 2.1.0-usb $T/revert.json
rm -rf $T
