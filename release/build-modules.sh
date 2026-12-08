#!/bin/sh
# Builds the kernel modules the MiaUI 3 image doesn't ship (input, WiFi, USB
# audio, NTFS; exFAT if the vendor driver builds as a module) for the image's
# own kernel: src/kernel-rg35xx's source, patches 0001-0026 and config. No
# MODVERSIONS in that config: a module loads if its vermagic matches
# ("3.10.37 SMP preempt mod_unload ARMv7 p2v8"), and that comes from the config.
#
#   CROSS=<prefix> build-modules.sh KERNEL_SRC OUT_DIR
#
# KERNEL_SRC: rg35xx-cfw/s500_kernel @81cc77b592, unpacked (patches applied here
# when it has no .git yet). CROSS: an ARM hard-float gcc 4.x prefix, e.g. Linaro
# GCC 4.9.4's .../bin/arm-linux-gnueabihf- (3.10 predates gcc 5).
set -eu
K=$(cd "$1" && pwd); OUT=$2
CROSS=${CROSS:?arm gcc prefix}
HERE=$(cd "$(dirname "$0")" && pwd); KR=$HERE/../src/kernel-rg35xx
B=${BUILD_DIR:-$K/../out}
if [ ! -d "$K/.git" ]; then
	git -C "$K" init -q && git -C "$K" add -A
	git -C "$K" -c user.name=b -c user.email=b@l commit -q -m pristine
	# the image's kernel: 0001-0026 (0027 is this fork's, built-in code only)
	git -C "$K" -c user.name=b -c user.email=b@l am -q --keep-cr $(ls "$KR"/patches/*.patch | grep -v /0027-)
fi
mkdir -p "$B" "$OUT"
cp "$KR/config/rg35xx.config" "$B/.config"
echo CONFIG_NTFS_FS=m >> "$B/.config" # read-only NTFS: none in the image
X="ARCH=arm CROSS_COMPILE=$CROSS O=$B HOSTCFLAGS=-fcommon KBUILD_BUILD_USER=koriki KBUILD_BUILD_HOST=rg35xx-test"
cd "$K"
${CROSS}gcc --version | head -1
make $X olddefconfig >/dev/null
make $X -j"$(nproc)" modules >"$B/modules.log" 2>&1 || { tail -40 "$B/modules.log"; exit 1; }
# exFAT is a bool there (off): the vendor driver as a module, if it builds so
make $X -j"$(nproc)" M="$K/fs/exfat" CONFIG_EXFAT_FS=m modules >"$B/exfat.log" 2>&1 || tail -15 "$B/exfat.log"
find "$B" "$K/fs/exfat" -name '*.ko' -exec cp {} "$OUT"/ \;
${CROSS}strip --strip-debug "$OUT"/*.ko
cd "$OUT"
for m in *.ko; do
	printf '%-24s %s\n' "$m" "$(${CROSS}objcopy -O binary -j .modinfo "$m" /dev/stdout | tr '\0' '\n' | sed -n 's/^vermagic=//p')"
done
for m in hid usbhid hid-generic xpad joydev cfg80211 mac80211 snd-usb-audio; do
	[ -f $m.ko ] || { echo "missing: $m.ko"; exit 1; }
done
