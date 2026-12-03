#!/bin/sh
# Builds the static wpa_supplicant and wpa_cli that usbhostd.sh uses for USB
# WiFi dongles, into skeleton/SYSTEM/usr/sbin. Static, so it runs whatever the
# console's libc is; glibc's floor is kernel 3.2 (the console runs 3.10).
#
# Source: Ubuntu 24.04's wpa 2.10 package (upstream 2.10 + Debian/Ubuntu
# security patches). Needs, on an Ubuntu 24.04 host with deb-src enabled:
#   apt-get install gcc-arm-linux-gnueabihf dpkg-dev   (+ qemu-user-static to test)
#
# Driver: wext only. The kernel's Realtek vendor drivers (8188eu, 8723bu) are
# cfg80211 drivers, and cfg80211 answers the wireless-extension ioctls
# (CONFIG_CFG80211_WEXT=y), so no libnl is needed. nl80211 in "-D nl80211,wext"
# is skipped by this build. WPA/WPA2-PSK and open networks; no EAP, no WPS.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$HERE/../../skeleton/SYSTEM/usr/sbin
W=${WORK:-$(mktemp -d)}
cd "$W"
[ -d src ] || { apt-get source -q --download-only wpa=2.10-21ubuntu0.4; dpkg-source -x --no-check wpa_2.10-*.dsc src; }
cd src/wpa_supplicant
cat > .config <<'CFG'
CONFIG_DRIVER_WEXT=y
CONFIG_CTRL_IFACE=y
CONFIG_BACKEND=file
CONFIG_TLS=internal
CONFIG_INTERNAL_LIBTOMMATH=y
CONFIG_NO_RANDOM_POOL=y
CONFIG_ELOOP_POLL=y
CFG
make -s clean >/dev/null 2>&1 || true
# flags through the environment: the Makefile adds its -I paths to CFLAGS
CC=arm-linux-gnueabihf-gcc LDFLAGS="-static -Wl,--gc-sections" \
	CFLAGS="-Os -march=armv7-a -mfpu=vfpv3-d16 -mfloat-abi=hard -ffunction-sections -fdata-sections" \
	make -s -j"$(nproc)" wpa_supplicant wpa_cli
arm-linux-gnueabihf-strip wpa_supplicant wpa_cli
cp wpa_supplicant wpa_cli "$OUT/"
command -v qemu-arm-static >/dev/null && qemu-arm-static "$OUT/wpa_supplicant" -v
echo "-> $OUT/wpa_supplicant, $OUT/wpa_cli"
