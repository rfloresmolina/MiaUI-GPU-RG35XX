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
	if grep -qE "$2" "$3"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi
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

[ $fail = 0 ] && echo "all passed" || { echo "--- log:"; cat "$T/tmp/usbhostd.log"; }
exit $fail
