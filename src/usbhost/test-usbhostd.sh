#!/bin/sh
# Runs usbhostd.sh against a fake sysfs (dry run: nothing is mounted or
# loaded) through plug, unplug and a switch to device mode, and checks the log
# and the state file. Usage: sh src/usbhost/test-usbhostd.sh (dash or busybox sh)
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
D=${1:-$HERE/../../skeleton/SYSTEM/usr/sbin/usbhostd.sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export USBHOST_SYS=$T/sys USBHOST_DEV=$T/dev USBHOST_TMP=$T/tmp USBHOST_DRY=1 \
	USBHOST_MODDIRS=$T/mods USBHOST_KICK=1
mkdir -p "$T/tmp" "$T/dev" "$T/mods" "$T/sys/module" "$T/sys/monitor/usb_port/config"
: > "$T/sys/monitor/usb_port/config/run"
fail=0
check() { # check <description> <grep pattern> <file>
	if grep -qE -- "$2" "$3"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi
}
dev() { # dev <bus id> <vid> <pid> <class> <product>
	d=$T/sys/devices/xhci/usb1/$1
	mkdir -p "$d/$1:1.0"
	echo "$2" > "$d/idVendor"; echo "$3" > "$d/idProduct"; echo "$5" > "$d/product"
	echo 480 > "$d/speed"; echo 100mA > "$d/bMaxPower"
	echo "$4" > "$d/$1:1.0/bInterfaceClass"; echo 00 > "$d/$1:1.0/bInterfaceSubClass"
	ln -s "$d" "$T/sys/bus/usb/devices/$1"
}
mkdir -p "$T/sys/bus/usb/devices" "$T/sys/devices/xhci/usb1" "$T/sys/block"
echo 1d6b > "$T/sys/devices/xhci/usb1/idVendor"
ln -s "$T/sys/devices/xhci/usb1" "$T/sys/bus/usb/devices/usb1"

# 1. start with nothing plugged: one VBUS cycle
USBHOST_KICK=1 timeout 2 sh "$D" run >/dev/null 2>&1
check "kick: VBUS cycled once at start" 'echo 2 > .*/config/run' "$T/tmp/usbhostd.log"

# 2. a USB stick with one partition
dev 1-1 0781 5567 08 "Cruzer Blade"
mkdir -p "$T/sys/devices/xhci/usb1/1-1/1-1:1.0/host0/target0:0:0/0:0:0:0/block/sda/sda1"
ln -s "$T/sys/devices/xhci/usb1/1-1/1-1:1.0/host0/target0:0:0/0:0:0:0" "$T/sys/devices/xhci/usb1/1-1/1-1:1.0/host0/target0:0:0/0:0:0:0/block/sda/device"
echo 8:1 > "$T/sys/devices/xhci/usb1/1-1/1-1:1.0/host0/target0:0:0/0:0:0:0/block/sda/sda1/dev"
ln -s "$T/sys/devices/xhci/usb1/1-1/1-1:1.0/host0/target0:0:0/0:0:0:0/block/sda" "$T/sys/block/sda"
sh "$D" once
check "stick: seen with its class" 'plugged: 1-1 0781:5567 classes \[08 \] "Cruzer Blade"' "$T/tmp/usbhostd.log"
check "stick: device node made from major:minor" 'mknod .*/dev/sda1 b 8 1' "$T/tmp/usbhostd.log"
check "stick: mounted as vfat" "mount -t vfat .* $T/tmp/usb/sda1" "$T/tmp/usbhostd.log"
check "state: device line" '^dev 1-1 0781:5567 08, Cruzer Blade' "$T/tmp/usbhost.state"
check "state: mount line" "^mount sda1 $T/tmp/usb/sda1 vfat" "$T/tmp/usbhost.state"

# 3. a MIDI keyboard (audio class), module present
dev 1-2 0944 0115 01 "MIDI keyboard"
: > "$T/mods/snd-usb-audio.ko"; : > "$T/mods/snd-usbmidi-lib.ko"
sh "$D" once
check "midi: plugged" 'plugged: 1-2 0944:0115 classes \[01 \]' "$T/tmp/usbhostd.log"
check "midi: usbmidi-lib loaded before snd-usb-audio" 'insmod .*snd-usbmidi-lib.ko' "$T/tmp/usbhostd.log"
check "midi: snd-usb-audio loaded" 'insmod .*snd-usb-audio.ko' "$T/tmp/usbhostd.log"
[ "$(grep -c ' plugged: 1-1' "$T/tmp/usbhostd.log")" = 1 ] && echo "ok   stick: handled once" || { echo "FAIL stick: handled more than once"; fail=1; }

# 4. the stick is pulled out
rm "$T/sys/bus/usb/devices/1-1" "$T/sys/block/sda"
sh "$D" once
check "unplug: logged" 'unplugged: 1-1' "$T/tmp/usbhostd.log"
check "unplug: lazy umount" "umount -l $T/tmp/usb/sda1" "$T/tmp/usbhostd.log"
if grep -q '^mount ' "$T/tmp/usbhost.state"; then echo "FAIL unplug: mount still in state"; fail=1; else echo "ok   unplug: mount gone from state"; fi

# 5. plugged again, then usbnet.sh switches the port to ADB
ln -s "$T/sys/devices/xhci/usb1/1-1" "$T/sys/bus/usb/devices/1-1"
ln -s "$T/sys/devices/xhci/usb1/1-1/1-1:1.0/host0/target0:0:0/0:0:0:0/block/sda" "$T/sys/block/sda"
sh "$D" once
echo adb > "$T/tmp/usb_mode"
sh "$D" once
check "device mode: unmounted with sync" "umount $T/tmp/usb/sda1\$" "$T/tmp/usbhostd.log"
if [ -s "$T/tmp/usbhost.state" ]; then echo "FAIL device mode: state not cleared"; fail=1; else echo "ok   device mode: state cleared"; fi

# 6. back to host mode: the stick is handled again
rm "$T/tmp/usb_mode"
sh "$D" once
[ "$(grep -c ' plugged: 1-1' "$T/tmp/usbhostd.log")" = 3 ] && echo "ok   host again: stick handled again" || { echo "FAIL host again"; fail=1; }

# 7. eject
sh "$D" eject
check "eject: sync + umount" "umount $T/tmp/usb/sda1\$" "$T/tmp/usbhostd.log"

# 8. a USB Ethernet adapter (vendor class), DHCP
mkdir -p "$T/bin" "$T/sys/class/net/eth0"
printf '#!/bin/sh\n' > "$T/bin/udhcpc"; chmod +x "$T/bin/udhcpc"
dev 1-3 0bda 8153 ff "USB 10/100/1000 LAN"
ln -s "$T/sys/devices/xhci/usb1/1-3/1-3:1.0" "$T/sys/class/net/eth0/device"
PATH="$T/bin:$PATH" sh "$D" once
check "ethernet: interface found" 'network interface eth0' "$T/tmp/usbhostd.log"
check "ethernet: brought up" 'ifconfig eth0 up' "$T/tmp/usbhostd.log"
check "ethernet: udhcpc with this script as hook" "udhcpc -i eth0 -b .* -s .*usbhostd.sh" "$T/tmp/usbhostd.log"
check "state: net line" '^net eth0' "$T/tmp/usbhost.state"

# 9. udhcpc gets a lease and calls back
interface=eth0 ip=192.168.1.50 subnet=255.255.255.0 router=192.168.1.1 dns="1.1.1.1 8.8.8.8" sh "$D" bound
check "dhcp: address set" 'ifconfig eth0 192.168.1.50 netmask 255.255.255.0 up' "$T/tmp/usbhostd.log"
check "dhcp: default route" 'route add default gw 192.168.1.1 dev eth0' "$T/tmp/usbhostd.log"
check "dhcp: DNS" 'DNS: 1.1.1.1 8.8.8.8' "$T/tmp/usbhostd.log"

# 10. a second adapter with a static address from ethernet.conf
mkdir -p "$T/sys/class/net/eth1"
printf 'ETH_IP=10.0.0.9\nETH_GW=10.0.0.1\nETH_DNS=9.9.9.9\n' > "$T/eth.conf"
dev 1-4 0b95 772b ff "AX88772B"
ln -s "$T/sys/devices/xhci/usb1/1-4/1-4:1.0" "$T/sys/class/net/eth1/device"
USBHOST_ETH_CONF=$T/eth.conf sh "$D" once
check "static: address" 'ifconfig eth1 10.0.0.9 netmask 255.255.255.0 up' "$T/tmp/usbhostd.log"
check "static: route" 'route add default gw 10.0.0.1 dev eth1' "$T/tmp/usbhostd.log"

# 11. the DHCP adapter is pulled out: its udhcpc stops
echo 4242 > "$T/tmp/udhcpc.eth0.pid"
rm "$T/sys/bus/usb/devices/1-3" "$T/sys/class/net/eth0/device"; rmdir "$T/sys/class/net/eth0"
sh "$D" once
check "unplug: udhcpc stopped" 'kill 4242' "$T/tmp/usbhostd.log"
check "unplug: interface gone" 'eth0 gone' "$T/tmp/usbhostd.log"
if grep -q '^net eth0' "$T/tmp/usbhost.state"; then echo "FAIL unplug: eth0 still in state"; fail=1; else echo "ok   unplug: eth0 gone from state"; fi
check "state: eth1 kept" '^net eth1' "$T/tmp/usbhost.state"

# 12. a WiFi dongle with no driver: its module is found by id and loaded
#     after what it depends on, then wpa_supplicant joins wifi.conf's network
printf 'license=GPL\0depends=fake_cfg\0alias=usb:v0BDAp8179d*dc*\0' > "$T/mods/8188eu.ko"
printf 'license=GPL\0depends=\0' > "$T/mods/fake_cfg.ko"
printf '#!/bin/sh\n' > "$T/bin/wpa_supplicant"; chmod +x "$T/bin/wpa_supplicant"
printf "WIFI_SSID='Mi \"red\"'\nWIFI_PSK='clave secreta'\nWIFI_COUNTRY=CL\n" > "$T/wifi.conf"
dev 1-5 0bda 8179 ff "802.11n NIC"
mkdir -p "$T/sys/class/net/wlan0/wireless" "$T/sys/class/net/p2p0"
ln -s "$T/sys/devices/xhci/usb1/1-5/1-5:1.0" "$T/sys/class/net/wlan0/device"
ln -s "$T/sys/devices/xhci/usb1/1-5/1-5:1.0" "$T/sys/class/net/p2p0/device"
PATH="$T/bin:$PATH" USBHOST_WIFI_CONF=$T/wifi.conf USBHOST_WPA_CONF=$T/none sh "$D" once
check "wifi: module found by its alias" 'driver for it: .*/8188eu.ko' "$T/tmp/usbhostd.log"
check "wifi: dependency loaded first" 'insmod .*/fake_cfg.ko' "$T/tmp/usbhostd.log"
[ "$(grep -n 'insmod .*fake_cfg.ko' "$T/tmp/usbhostd.log" | cut -d: -f1)" -lt "$(grep -n 'insmod .*8188eu.ko' "$T/tmp/usbhostd.log" | cut -d: -f1)" ] \
	&& echo "ok   wifi: order" || { echo "FAIL wifi: order"; fail=1; }
check "wifi: wpa_supplicant started" 'wpa_supplicant -B -i wlan0 -c .*/wpa_supplicant.wlan0.conf -P .* -D nl80211,wext' "$T/tmp/usbhostd.log"
check "wifi: ssid as hex (quotes and spaces)" "ssid=$(printf 'Mi "red"' | od -An -tx1 | tr -d ' \n')\$" "$T/tmp/wpa_supplicant.wlan0.conf"
check "wifi: passphrase" '^	psk="clave secreta"$' "$T/tmp/wpa_supplicant.wlan0.conf"
check "wifi: country" '^country=CL$' "$T/tmp/wpa_supplicant.wlan0.conf"
check "wifi: then DHCP" 'udhcpc -i wlan0 ' "$T/tmp/usbhostd.log"
check "state: wifi line" '^wifi wlan0 Mi "red"$' "$T/tmp/usbhost.state"
if grep -q 'p2p0' "$T/tmp/usbhostd.log"; then echo "FAIL wifi: p2p0 touched"; fail=1; else echo "ok   wifi: p2p0 left alone"; fi
[ "$(stat -c %a "$T/tmp/wpa_supplicant.wlan0.conf")" = 600 ] && echo "ok   wifi: conf readable by owner only" || { echo "FAIL wifi: conf mode"; fail=1; }

# 13. the dongle is pulled out: wpa_supplicant stops, its conf is removed
echo 5151 > "$T/tmp/wpa_supplicant.wlan0.pid"
rm "$T/sys/bus/usb/devices/1-5"; rm -rf "$T/sys/class/net/wlan0" "$T/sys/class/net/p2p0"
sh "$D" once
check "wifi unplug: wpa_supplicant stopped" 'kill 5151' "$T/tmp/usbhostd.log"
[ -e "$T/tmp/wpa_supplicant.wlan0.conf" ] && { echo "FAIL wifi unplug: conf left"; fail=1; } || echo "ok   wifi unplug: conf removed"
if grep -q '^wifi wlan0' "$T/tmp/usbhost.state"; then echo "FAIL wifi unplug: state"; fail=1; else echo "ok   wifi unplug: gone from state"; fi

# 14. no wifi.conf: says what to write
printf 'license=GPL\0alias=usb:v0BDApB720d*dc*\0' > "$T/mods/8723bu.ko"
dev 1-6 0bda b720 ff "RTL8723BU"
mkdir -p "$T/sys/class/net/wlan1/wireless"; ln -s "$T/sys/devices/xhci/usb1/1-6/1-6:1.0" "$T/sys/class/net/wlan1/device"
USBHOST_WIFI_CONF=$T/none USBHOST_WPA_CONF=$T/none sh "$D" once
check "wifi: no network set, said so" 'wlan1: WiFi, but no network set' "$T/tmp/usbhostd.log"

# 14b. MiaUI 3: a HID pad, its drivers as modules (hid, usbhid, hid-generic)
dev 1-9 0079 0006 03 "Generic USB Joystick"
: > "$T/mods/hid.ko"; : > "$T/mods/usbhid.ko"; : > "$T/mods/hid-generic.ko"; : > "$T/mods/joydev.ko"
sh "$D" once
check "hid: hid loaded" 'insmod .*/hid.ko' "$T/tmp/usbhostd.log"
check "hid: usbhid loaded" 'insmod .*/usbhid.ko' "$T/tmp/usbhostd.log"
check "hid: hid-generic loaded" 'insmod .*/hid-generic.ko' "$T/tmp/usbhostd.log"
check "hid: joydev loaded" 'insmod .*/joydev.ko' "$T/tmp/usbhostd.log"
[ "$(grep -n 'insmod .*/hid.ko' "$T/tmp/usbhostd.log" | head -n 1 | cut -d: -f1)" -lt "$(grep -n 'insmod .*/usbhid.ko' "$T/tmp/usbhostd.log" | head -n 1 | cut -d: -f1)" ] \
	&& echo "ok   hid: hid before usbhid" || { echo "FAIL hid: hid before usbhid"; fail=1; }
rm "$T/sys/bus/usb/devices/1-9"
sh "$D" once

# 14c. MiaUI 3: an XInput pad with xpad as a module, not loaded yet
dev 2-1 045e 028e ff "Controller"
echo 5d > "$T/sys/devices/xhci/usb1/2-1/2-1:1.0/bInterfaceSubClass"
echo 01 > "$T/sys/devices/xhci/usb1/2-1/2-1:1.0/bInterfaceProtocol"
: > "$T/mods/xpad.ko"
sh "$D" once
check "xinput: xpad module loaded" 'insmod .*/xpad.ko' "$T/tmp/usbhostd.log"
rm "$T/sys/bus/usb/devices/2-1"
sh "$D" once

# 14d. an exFAT stick: its signature read, exfat.ko loaded for it; then a
# card reader with no card (size 0): said so, nothing mounted
dev 1-8 0781 5581 08 "Ultra"
b8=$T/sys/devices/xhci/usb1/1-8/1-8:1.0/host1/target1:0:0/1:0:0:0/block/sdc
mkdir -p "$b8/sdc1"; ln -s "$T/sys/devices/xhci/usb1/1-8/1-8:1.0/host1/target1:0:0/1:0:0:0" "$b8/device"
echo 8:33 > "$b8/sdc1/dev"; echo 1000 > "$b8/size"; ln -s "$b8" "$T/sys/block/sdc"
printf '\353\166\220EXFAT   ' > "$T/dev/sdc1"
: > "$T/mods/exfat.ko"
sh "$D" once
check "exfat: signature read" 'sdc1: exfat' "$T/tmp/usbhostd.log"
check "exfat: its module loaded" 'insmod .*/exfat.ko' "$T/tmp/usbhostd.log"
check "exfat: mounted as exfat" "mount -t exfat .* $T/tmp/usb/sdc1" "$T/tmp/usbhostd.log"
rm "$T/sys/bus/usb/devices/1-8" "$T/sys/block/sdc"
sh "$D" once
dev 1-10 05e3 0751 08 "USB Storage"
b10=$T/sys/devices/xhci/usb1/1-10/1-10:1.0/host2/target2:0:0/2:0:0:0/block/sdd
mkdir -p "$b10"; ln -s "$T/sys/devices/xhci/usb1/1-10/1-10:1.0/host2/target2:0:0/2:0:0:0" "$b10/device"
echo 8:48 > "$b10/dev"; echo 0 > "$b10/size"; ln -s "$b10" "$T/sys/block/sdd"
sh "$D" once
check "card reader: no medium said" 'sdd: no medium' "$T/tmp/usbhostd.log"
grep -q "mount -t .*/sdd" "$T/tmp/usbhostd.log" && { echo "FAIL card reader: a mount tried"; fail=1; } || echo "ok   card reader: no mount tried"
rm "$T/sys/bus/usb/devices/1-10" "$T/sys/block/sdd"
sh "$D" once

# 15. an XInput pad from a maker xpad does not list (8BitDo receiver, X mode)
mkdir -p "$T/sys/bus/usb/drivers/xpad"
dev 1-7 2dc8 3106 ff "8BitDo Receiver"
d7=$T/sys/devices/xhci/usb1/1-7
echo 5d > "$d7/1-7:1.0/bInterfaceSubClass"; echo 01 > "$d7/1-7:1.0/bInterfaceProtocol"
mkdir -p "$d7/1-7:1.1"; echo ff > "$d7/1-7:1.1/bInterfaceClass"; echo 5d > "$d7/1-7:1.1/bInterfaceSubClass"; echo 03 > "$d7/1-7:1.1/bInterfaceProtocol"
ln -s "$T/sys/bus/usb/drivers/xpad" "$d7/1-7:1.1/driver" # as if new_id made xpad take it too
sh "$D" once
check "xinput: id given to xpad" 'echo 2dc8 3106 ff > .*/drivers/xpad/new_id' "$T/tmp/usbhostd.log"
check "xinput: non-pad interface let go" 'echo 1-7:1.1 > .*/xpad/unbind' "$T/tmp/usbhostd.log"
if grep -q 'driver for it: .*1-7\|udhcpc -i .*1-7' "$T/tmp/usbhostd.log"; then echo "FAIL xinput: treated as network"; fail=1; else echo "ok   xinput: not treated as network"; fi

# 16. the Quick Menu's scan: wpa_cli scan, then its results into wifi-scan
#     (wlan1 from 14 is up, with no network; its wpa_supplicant runs for this)
cat > "$T/bin/wpa_cli" <<'CLI'
#!/bin/sh
echo "$*" >> "$WPA_CLI_LOG"
case "$*" in *scan_results*)
	printf 'bssid / frequency / signal level / flags / ssid\n'
	printf '00:11:22:33:44:55\t2412\t-40\t[WPA2-PSK-CCMP][ESS]\tCasa\n'
	printf '66:77:88:99:aa:bb\t2437\t-70\t[ESS]\tCafe libre\n';;
esac
CLI
chmod +x "$T/bin/wpa_cli"
: > "$T/tmp/wpa_supplicant.wlan1.conf"
PATH="$T/bin:$PATH" WPA_CLI_LOG=$T/cli.log USBHOST_SCAN_WAIT=0 USBHOST_WPA_CONF=$T/none sh "$D" wifi-scan; echo "rc=$?" >> "$T/cli.log"
check "scan: asked on wlan1" "-p $T/tmp/wpa_supplicant -i wlan1 scan\$" "$T/cli.log"
check "scan: exit 0" '^rc=0$' "$T/cli.log"
check "scan: results kept" '	Cafe libre$' "$T/tmp/wifi-scan"

# 17. the Quick Menu sets a network: wifi.conf rewritten (other lines kept,
#     quotes safe), wpa_supplicant restarted on it, DHCP asked at once
printf "WIFI_COUNTRY=CL\nWIFI_SSID='Vieja'\nWIFI_PSK='vieja'\n" > "$T/wifi2.conf"
echo 777 > "$T/tmp/wpa_supplicant.wlan1.pid"; echo 888 > "$T/tmp/udhcpc.wlan1.pid"
PATH="$T/bin:$PATH" USBHOST_WIFI_CONF=$T/wifi2.conf USBHOST_WPA_CONF=$T/none \
	WIFI_NEW_SSID="Casa" WIFI_NEW_PSK="it's \"x\" \$HOME" sh "$D" wifi-set
check "set: country kept" '^WIFI_COUNTRY=CL$' "$T/wifi2.conf"
[ "$(grep -c '^WIFI_SSID=' "$T/wifi2.conf")" = 1 ] && echo "ok   set: one SSID line" || { echo "FAIL set: SSID lines"; fail=1; }
( . "$T/wifi2.conf"; [ "$WIFI_SSID" = Casa ] && [ "$WIFI_PSK" = "it's \"x\" \$HOME" ] ) && echo "ok   set: values read back exactly" || { echo "FAIL set: values"; cat "$T/wifi2.conf"; fail=1; }
check "set: old wpa_supplicant stopped" 'kill 777$' "$T/tmp/usbhostd.log"
check "set: joining the new one" 'wlan1: joining Casa' "$T/tmp/usbhostd.log"
check "set: DHCP renewed" 'kill -USR1 888' "$T/tmp/usbhostd.log"
check "set: generated conf has its psk" 'psk="it'"'"'s "x" \$HOME"' "$T/tmp/wpa_supplicant.wlan1.conf"
check "state: wifi line with the new ssid" '^wifi wlan1 Casa$' "$T/tmp/usbhost.state"
[ "$(stat -c %a "$T/wifi2.conf")" = 600 ] && echo "ok   set: wifi.conf owner-only" || { echo "FAIL set: wifi.conf mode"; fail=1; }

# 18. a wifi.conf written on Windows: CRLF line ends and a byte order mark
printf '\357\273\277WIFI_SSID='"'"'Oficina'"'"'\r\nWIFI_PSK='"'"'clave1234'"'"'\r\nWIFI_COUNTRY=CL\r\n' > "$T/wifi3.conf"
rm -f "$T/tmp/wpa_supplicant.wlan1.pid"
PATH="$T/bin:$PATH" USBHOST_WIFI_CONF=$T/wifi3.conf USBHOST_WPA_CONF=$T/none WIFI_NEW_SSID=Otra WIFI_NEW_PSK=otraclave1 sh "$D" wifi-set
if grep -q "$(printf '\r')" "$T/wifi3.conf"; then echo "FAIL crlf: \\r left in wifi.conf"; fail=1; else echo "ok   crlf: wifi.conf rewritten without \\r"; fi
[ "$(grep -c '^WIFI_SSID=' "$T/wifi3.conf")" = 1 ] && [ "$(grep -c 'WIFI_SSID=' "$T/wifi3.conf")" = 1 ] && echo "ok   bom: the old SSID line went" || { echo "FAIL bom: SSID lines"; cat -A "$T/wifi3.conf"; fail=1; }
check "crlf: country kept, clean" '^WIFI_COUNTRY=CL$' "$T/wifi3.conf"
check "crlf: conf read clean" '^country=CL$' "$T/tmp/wpa_supplicant.wlan1.conf"
printf '\357\273\277WIFI_SSID='"'"'Oficina'"'"'\r\nWIFI_PSK='"'"'clave1234'"'"'\r\n' > "$T/wifi4.conf"
PATH="$T/bin:$PATH" USBHOST_WIFI_CONF=$T/wifi4.conf USBHOST_WPA_CONF=$T/none WIFI_NEW_SSID=x sh "$D" wifi-set >/dev/null 2>&1
( USBHOST_WIFI_CONF=$T/wifi5.conf; printf '\357\273\277WIFI_SSID='"'"'Oficina'"'"'\r\nWIFI_PSK='"'"'clave1234'"'"'\r\n' > "$T/wifi5.conf"
  eval "$(sed -n '/^conf_text()/p;/^source_conf()/p' "$D")"; source_conf "$T/wifi5.conf"
  [ "$WIFI_SSID" = Oficina ] && [ "$WIFI_PSK" = clave1234 ] ) && echo "ok   crlf+bom: values read exactly" || { echo "FAIL crlf+bom: values"; fail=1; }

# 19. run mode with devices plugged: the loop outlives several passes (its
#     counter once shared a name with pass's loops and died on "1-1.4")
dev 1-9.2 046d c52b 03 "Unifying Receiver"
: > "$T/tmp/usbhostd.log"
timeout 3 sh "$D" run >/dev/null 2>&1
check "run: still running when stopped after 3 s" ' stop$' "$T/tmp/usbhostd.log"
if grep -q 'syntax error' "$T/tmp/usbhostd.log"; then echo "FAIL run: shell error in the log"; fail=1; else echo "ok   run: no shell error"; fi

# 20. udev: udevd with the input rules only, then the input devices announced
mkdir -p "$T/udev/etc" "$T/udev/lib" "$T/udev/run"
for r in 60-hdmi 80-headset 99-gpio-keys-polled 99-joysticks-exotics; do : > "$T/udev/etc/$r.rules"; done
for r in 50-udev-default 60-input-id 70-joystick 80-drivers 80-net-name-slot; do : > "$T/udev/lib/$r.rules"; done
printf '#!/bin/sh\nexit 0\n' > "$T/udevd"; chmod +x "$T/udevd"
: > "$T/tmp/usbhostd.log"
USBHOST_UDEVD=$T/udevd USBHOST_UDEV_RUN=$T/udev/run USBHOST_UDEV_RULES="$T/udev/etc $T/udev/lib" sh "$D" udev
L=$T/tmp/usbhostd.log
for r in 99-gpio-keys-polled 99-joysticks-exotics 50-udev-default 60-input-id 70-joystick; do
	check "udev: $r kept" "cp .*/$r.rules " "$L"
done
for r in 60-hdmi 80-headset 80-drivers 80-net-name-slot; do
	if grep -q "$r.rules" "$L"; then echo "FAIL udev: $r copied"; fail=1; else echo "ok   udev: $r left out"; fi
done
check "udev: rules over both dirs" "mount --bind .*/udev-rules .*/udev/lib$" "$L"
check "udev: udevd started" "udevd -d$" "$L"
check "udev: input devices announced" "udevadm trigger --subsystem-match=input --action=add" "$L"
: > "$T/udev/run/control"; : > "$L"
USBHOST_UDEVD=$T/udevd USBHOST_UDEV_RUN=$T/udev/run sh "$D" udev
check "udev: not twice" "already running" "$L"

[ $fail = 0 ] && echo "all passed" || { echo "--- log:"; cat "$T/tmp/usbhostd.log"; }
exit $fail
