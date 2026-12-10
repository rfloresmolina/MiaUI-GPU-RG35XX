#!/bin/sh
# usbhostd.sh: what to do with devices plugged into the USB port while it is
# a host (how it boots, and after "usbnet.sh off"). udevd is not running on
# MiaUI, so nothing else reacts to a plug: this polls /sys/bus/usb/devices
# once a second and, per interface class:
#
#   08 mass storage  each partition (or the whole disk) is mounted under
#                    $MNT/<sdXN> (vfat, exfat, ntfs read-only); unplugged ->
#                    lazy umount. "usbhostd.sh eject" unmounts them cleanly.
#   01 audio / MIDI  loads snd-usb-audio and what it needs, if the modules
#                    are on the console ($MODDIRS): /dev/snd/pcmC1*, midiC1D0
#   network          any device that brings up a network interface (USB
#                    Ethernet: ASIX, RTL8152/8153, CDC ECM/NCM...): the
#                    interface comes up with DHCP (udhcpc, with this script
#                    as its hook) or the static address in $ETH_CONF; its
#                    router and DNS become the console's. Unplugged -> its
#                    udhcpc stops. The web manager starts on it only if
#                    $ETH_CONF says ETH_SERVICES=1 (a LAN isn't a USB cable).
#   WiFi             a USB WiFi dongle: its driver is loaded (below), then
#                    wpa_supplicant joins the network in $WIFI_CONF (or a
#                    whole $WPA_CONF) and the interface gets an address like
#                    an Ethernet one. Drivers in this kernel: RTL8188EUS
#                    (8188eu.ko), RTL8723BU (8723bu.ko); any other with a
#                    module built for this kernel.
#   ff/5d XInput     Xbox 360 style pads and 2.4 GHz receivers (8BitDo, 360
#                    wireless clones) whose maker xpad does not know: they
#                    are handed to xpad by id (new_id), on its pad interface.
#   03 HID, 02/0a CDC, 09 hub: built into the kernel, only logged
#   e0 Bluetooth: nothing (use pads with a 2.4 GHz USB receiver instead)
#
# A device that no driver took is looked up in the modules ($MODDIRS): the
# .ko whose aliases name its vid:pid is loaded, with what it depends on. So
# a driver is added by copying its .ko to /userdata/Profile/modules. Firmware
# that a driver asks for is looked for in $FW_DIR (firmware_class's path).
#
# The port is left alone while usbnet.sh has it in a device mode (adb, net:
# /tmp/usb_mode) or in "link" (usblink_host.py drives the other console).
# usbnet.sh calls "usbhostd.sh eject" before it switches to device mode.
#
# At start, if nothing is enumerated, the monitor is asked once to cycle VBUS
# (run=2: off 500 ms, back on if a device is seen): other firmwares on this
# kernel report that devices plugged at boot need re-plugging. USBHOST_KICK=0
# turns that off.
#
# State for minui and tools: $STATE, "dev <bus id> <vid:pid> <classes> <name>",
# "mount <partition> <dir> <fs>", "net <interface> <ip>" and "wifi <interface>
# <ssid>" lines, rewritten on every change.
# Log: /tmp/usbhostd.log. Nothing is written to the SD card.
#
#   usbhostd.sh          the daemon (S09usbhost starts it)
#   usbhostd.sh once     one pass, then exit
#   usbhostd.sh eject    unmount every USB partition (sync first)
#   usbhostd.sh status   the state file
#   usbhostd.sh udev     udevd with the input rules (at boot, before minui)
#   usbhostd.sh wifi-scan   the networks around, into $TMP/wifi-scan
#   usbhostd.sh wifi-set    WIFI_NEW_SSID / WIFI_NEW_PSK (environment) into
#                           $WIFI_CONF, and join it (the Quick Menu's)
#
# Testing off the console: USBHOST_SYS / USBHOST_DEV / USBHOST_TMP point at
# a fake tree, USBHOST_DRY=1 logs mount/insmod/mknod/sysfs writes instead of
# doing them (reads still happen).

SYS=${USBHOST_SYS:-/sys}
DEV=${USBHOST_DEV:-/dev}
PROC=${USBHOST_PROC:-/proc}
TMP=${USBHOST_TMP:-/tmp}
DRY=${USBHOST_DRY:-0}
KICK=${USBHOST_KICK:-1}
MNT=${USBHOST_MNT:-$TMP/usb}
MODDIRS=${USBHOST_MODDIRS:-"/lib/modules/$(uname -r) /lib/modules /userdata/Profile/modules"}
ETH_CONF=${USBHOST_ETH_CONF:-/userdata/Profile/ethernet.conf}
WIFI_CONF=${USBHOST_WIFI_CONF:-/userdata/Profile/wifi.conf}
WPA_CONF=${USBHOST_WPA_CONF:-/userdata/Profile/wpa_supplicant.conf}
FW_DIR=${USBHOST_FW:-/userdata/Profile/firmware}
LOG=$TMP/usbhostd.log
STATE=$TMP/usbhost.state
SEEN=$TMP/usbhost.seen # bus ids handled, so each device is handled once
MON=$SYS/monitor/usb_port
MODE_FILE=$TMP/usb_mode
SELF=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
WEBMAN=$(dirname "$SELF")/miaui-web-manager
# where else a wpa_supplicant may be: next to this script, or on the SD
BINDIRS=${USBHOST_BINDIRS:-"$(dirname "$SELF") /userdata/Profile/bin"}

log() { echo "$(date +%H:%M:%S) $*" >> "$LOG"; }

# A command that changes something: logged with its result, or only logged
# in a dry run
act() {
	log "\$ $*"
	[ "$DRY" = 1 ] && return 0
	out=$("$@" 2>&1); rc=$?
	[ -n "$out" ] && log "  | $out"
	[ $rc = 0 ] || log "  -> exit $rc"
	return $rc
}

# Is the port ours? Not while usbnet.sh has it as a device or in link mode.
port_is_host() {
	mode=$(cat "$MODE_FILE" 2>/dev/null)
	[ -z "$mode" ] || [ "$mode" = off ]
}

attr() { cat "$1/$2" 2>/dev/null; }

# The devices: bus ids such as 1-1 or 1-1.2, root hubs (usbN) left out
devices() {
	for d in "$SYS"/bus/usb/devices/*; do
		n=${d##*/}
		case "$n" in usb*|*:*) continue;; esac
		[ -e "$d/idVendor" ] && echo "$n"
	done
}

# The interface classes of a device, as "08 03"
classes() {
	for i in "$SYS/bus/usb/devices/$1"/"$1":*; do
		[ -e "$i/bInterfaceClass" ] && attr "$i" bInterfaceClass
	done | sort -u | tr '\n' ' '
}

# ---- audio / MIDI ---------------------------------------------------------

findmod() { # the path of a .ko by name, in $MODDIRS
	for d in $MODDIRS; do
		f=$(find "$d" -name "$1.ko" 2>/dev/null | head -n 1)
		[ -n "$f" ] && { echo "$f"; return 0; }
	done
	return 1
}
loaded() { # built in (a folder in /sys/module) or loaded
	[ -d "$SYS/module/$1" ] || grep -q "^$1 " /proc/modules 2>/dev/null
}
load_usb_audio() {
	if loaded snd_usb_audio; then log "  snd-usb-audio already there"; return 0; fi
	# dependencies first; rawmidi/hwdep may be built in (then not found here)
	for m in snd-rawmidi snd-hwdep snd-usbmidi-lib snd-usb-audio; do
		loaded "$(echo "$m" | tr - _)" && continue
		f=$(findmod "$m") || {
			[ "$m" = snd-usb-audio ] && { log "  snd-usb-audio.ko not found in: $MODDIRS"; return 1; }
			continue
		}
		act insmod "$f" || return 1
	done
}

# ---- drivers by id -------------------------------------------------------

# Did a driver take any interface of the device?
claimed() {
	for i in "$SYS/bus/usb/devices/$1"/"$1":*; do
		[ -e "$i/driver" ] && return 0
	done
	return 1
}
upper() { echo "$1" | tr a-f A-F; }
# The .ko in $MODDIRS whose aliases name usb vid:pid ("alias=usb:v0BDAp8179d*")
module_for() {
	pat="alias=usb:v$(upper "$1")p$(upper "$2")d"
	for d in $MODDIRS; do
		f=$(find "$d" -name '*.ko' 2>/dev/null | while read -r k; do grep -q "$pat" "$k" && { echo "$k"; break; }; done)
		[ -n "$f" ] && { echo "$f"; return 0; }
	done
	return 1
}
# insmod a .ko, after the modules its "depends=" names (a subshell per level:
# sh has no local variables)
load_ko() {
	name=$(basename "$1" .ko | tr - _)
	loaded "$name" && return 0
	deps=$(tr '\0' '\n' < "$1" 2>/dev/null | sed -n 's/^depends=//p' | head -n 1 | tr , ' ')
	for dep in $deps; do
		loaded "$dep" && continue
		f=$(findmod "$dep" || findmod "$(echo "$dep" | tr _ -)") || { log "  $dep (needed by $name) not found in: $MODDIRS"; return 1; }
		( load_ko "$f" ) || return 1
	done
	act insmod "$1"
}
# A device no driver took: its module, if there is one
load_driver() {
	claimed "$1" && return 0
	[ "$DRY" = 1 ] || sleep 1 # built-in drivers bind right after enumeration
	claimed "$1" && return 0
	d=$SYS/bus/usb/devices/$1
	f=$(module_for "$(attr "$d" idVendor)" "$(attr "$d" idProduct)") || return 1
	log "  driver for it: $f"
	load_ko "$f"
}

# ---- input drivers ---------------------------------------------------------
#
# MiaUI 3's kernel has the USB input drivers as modules (hid, usbhid,
# hid-generic, xpad, joydev); the stock kernel had them built in. They are
# loaded when the first pad shows up: built in, they count as loaded.

load_mods() { # load_mods <module>...: each one, after what it depends on
	r=0
	for m in "$@"; do
		loaded "$(echo "$m" | tr - _)" && continue
		f=$(findmod "$m" || findmod "$(echo "$m" | tr - _)") || { log "  $m.ko not found in: $MODDIRS"; r=1; continue; }
		( load_ko "$f" ) || r=1
	done
	return $r
}

# ---- udevd, for SDL's pad hotplug ------------------------------------------
#
# SDL finds pads through libudev: a joystick is a device whose udev database
# entry says ID_INPUT_JOYSTICK=1, and a pad plugged later is announced by
# udevd. MiaUI does not run udevd (D10udev is off) and its /run/udev, with the
# entries of the image's built-in devices, is on the read-only root: a USB pad
# was never a joystick for SDL. Worse, libudev (systemd 243) does not listen
# for announcements at all in a program that started while no udevd ran. So
# S09usbhost calls "usbhostd.sh udev" at boot, before minui: udevd runs with a
# copy of /run/udev in $TMP and only the input rules (pads, keyboards, mice;
# not the HDMI, headset, network or driver ones, which hdmid and this script
# do), and the input devices already there are announced once.
UDEV_KEEP="50-udev-default 60-input-id 60-evdev 60-persistent-input 70-joystick 70-mouse 70-touchpad 98-keyboards-exotics 99-gpio-keys-polled 99-joysticks-exotics 99-n64adapter 99-stadia-controller 99-steam-controller 99-wheels"
UDEVD=${USBHOST_UDEVD:-/sbin/udevd}
UDEV_RUN=${USBHOST_UDEV_RUN:-/run/udev}
UDEV_RULES_DIRS=${USBHOST_UDEV_RULES:-"/etc/udev/rules.d /lib/udev/rules.d"}
udev_up() {
	[ -x "$UDEVD" ] || { log "udev: no $UDEVD"; return 0; }
	if [ -e "$UDEV_RUN/control" ]; then log "udev: udevd already running"; return 0; fi
	log "udev: udevd with the input rules only (pads plugged later reach SDL)"
	# a writable /run/udev, with what the image has in it
	if ! ( : > "$UDEV_RUN/.w" ) 2>/dev/null; then
		act rm -rf "$TMP/udev-run"
		act cp -a "$UDEV_RUN" "$TMP/udev-run" || return 1
		act mount --bind "$TMP/udev-run" "$UDEV_RUN" || return 1
	else
		rm -f "$UDEV_RUN/.w"
	fi
	# the rules: those in $UDEV_KEEP, from wherever they are
	R=$TMP/udev-rules
	act mkdir -p "$R"
	for k in $UDEV_KEEP; do
		for d in $UDEV_RULES_DIRS; do
			[ -f "$d/$k.rules" ] && { act cp "$d/$k.rules" "$R/"; break; }
		done
	done
	for d in $UDEV_RULES_DIRS; do
		[ -d "$d" ] && ! grep -q " $d " "$PROC/mounts" 2>/dev/null && act mount --bind "$R" "$d"
	done
	act "$UDEVD" -d || return 1
	act udevadm trigger --subsystem-match=input --action=add
	[ "$DRY" = 1 ] || udevadm settle --timeout=5 2>/dev/null || :
}

load_hid() {
	load_mods hid usbhid hid-generic || return 1
	# /dev/input/js* too, for the ports that read those; SDL needs only event*
	loaded joydev || { f=$(findmod joydev) && ( load_ko "$f" ); } || :
}

# ---- XInput pads ----------------------------------------------------------
#
# xpad takes Xbox 360 pads only from the makers it lists. Others
# (8BitDo receivers in X mode, 360 wireless clones, newer PowerA...) carry
# the same interface (class ff, subclass 5d, protocol 01 wired / 81 wireless):
# xpad is given their vid:pid, then lets go of the device's other interfaces
# (headset, plugin, security), which it would otherwise also take.

xinput_ifaces() { # the pad interfaces of a device
	for i in "$SYS/bus/usb/devices/$1"/"$1":*; do
		[ "$(attr "$i" bInterfaceClass)" = ff ] && [ "$(attr "$i" bInterfaceSubClass)" = 5d ] || continue
		case "$(attr "$i" bInterfaceProtocol)" in 01|81) echo "${i##*/}";; esac
	done
}
xpad_bind() {
	x=$SYS/bus/usb/drivers/xpad
	[ -d "$x" ] || { log "  XInput pad, but no xpad driver in this kernel"; return 0; }
	pads=$(xinput_ifaces "$1")
	# a pad xpad knows is bound right after enumeration: wait for that before
	# taking it for one it doesn't (new_id would then also bind its other
	# interfaces, and every later device with that id)
	t=0
	while :; do
		for i in $pads; do [ -e "$SYS/bus/usb/devices/$1/$i/driver" ] && { log "  XInput pad: xpad has it"; return 0; }; done
		[ $t -ge 2 ] || [ "$DRY" = 1 ] && break
		sleep 1; t=$((t + 1))
	done
	d=$SYS/bus/usb/devices/$1
	log "  XInput pad unknown to xpad: adding its id"
	if [ "$DRY" = 1 ]; then log "\$ echo $(attr "$d" idVendor) $(attr "$d" idProduct) ff > $x/new_id"
	else echo "$(attr "$d" idVendor) $(attr "$d" idProduct) ff" > "$x/new_id" 2>/dev/null || log "  -> new_id refused"; fi
	for i in "$d"/"$1":*; do
		n=${i##*/}
		echo "$pads" | grep -qx "$n" && continue
		case "$(readlink "$i/driver" 2>/dev/null)" in
			*/xpad) if [ "$DRY" = 1 ]; then log "\$ echo $n > $x/unbind"; else echo "$n" > "$x/unbind"; fi
				log "  $n is not a pad: unbound";;
		esac
	done
}

# ---- storage --------------------------------------------------------------

# The block devices (sda, sdb...) that belong to a USB device
disks_of() {
	for b in "$SYS"/block/sd*; do
		[ -e "$b" ] || continue
		case "$(readlink -f "$b/device" 2>/dev/null)" in
			*/"$1"/*|*/"$1":*) echo "${b##*/}";;
		esac
	done
}
parts_of() { # its partitions, or the disk itself if it has none
	p=$(cd "$SYS/block/$1" 2>/dev/null && ls -d "$1"[0-9]* 2>/dev/null)
	echo "${p:-$1}"
}
devnode() { # /dev/<name>, made from sysfs's major:minor if devtmpfs lacks it
	n=$DEV/$1
	[ -b "$n" ] && { echo "$n"; return; }
	f=$SYS/block/$1/dev; [ -e "$f" ] || f=$SYS/block/${1%%[0-9]*}/$1/dev
	mm=$(cat "$f" 2>/dev/null)
	[ -n "$mm" ] && act mknod "$n" b "${mm%%:*}" "${mm##*:}"
	echo "$n"
}
fs_sig() { # what the boot sector says: exfat, ntfs, vfat, or nothing
	at() { dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | od -A n -c 2>/dev/null | tr -d ' \n'; }
	case $(at "$1" 3 8) in EXFAT*) echo exfat; return;; NTFS*) echo ntfs; return;; esac
	case $(at "$1" 54 5)$(at "$1" 82 5) in *FAT*) echo vfat;; esac
}
has_fs() { grep -q "[[:space:]]$1\$" "$PROC/filesystems" 2>/dev/null; }
mount_part() {
	dir=$MNT/$1
	grep -q " $dir " /proc/mounts 2>/dev/null && return 0
	node=$(devnode "$1")
	# the kernel's own drivers first; exFAT and NTFS may be modules ($MODDIRS)
	sig=$(fs_sig "$node")
	[ -n "$sig" ] && log "  $1: $sig"
	case $sig in exfat|ntfs) has_fs "$sig" || load_mods "$sig" || :;; esac
	act mkdir -p "$dir"
	tried=
	for fs in $sig vfat exfat ntfs; do # what the boot sector says first
		case " $tried " in *" $fs "*) continue;; esac
		tried="$tried $fs"
		# a driver this kernel has: the others can't mount anything (and only
		# add "No such device" to the log)
		has_fs $fs || [ "$DRY" = 1 ] || continue
		case $fs in
			vfat) opt=rw,noatime,utf8,shortname=mixed;;
			exfat) opt=rw,noatime;;
			ntfs) opt=ro,noatime,nls=utf8;; # the 3.10 driver's write support is unsafe
		esac
		if act mount -t $fs -o $opt "$node" "$dir"; then
			log "  mounted $1 on $dir ($fs)"
			echo "mount $1 $dir $fs" >> "$STATE.mounts"
			return 0
		fi
	done
	case $sig in
		exfat|ntfs) log "  $1 is $sig and this kernel has no $sig driver ($sig.ko not in: $MODDIRS): FAT32 always works";;
		*) log "  $1: no filesystem we know (vfat, exfat, ntfs)";;
	esac
	act rmdir "$dir"
	return 1
}
mount_storage() { # waits a little for the SCSI disk, and its partitions, to show up
	t=0
	while [ $t -lt 10 ]; do
		disks=$(disks_of "$1")
		[ -n "$disks" ] && break
		sleep 1; t=$((t + 1))
	done
	[ -z "$disks" ] && { log "  no block device appeared for $1"; return 1; }
	for d in $disks; do
		# the partition table is read a moment after the disk appears: a disk
		# with no partitions yet gets 3 s more before it is taken as a whole
		t=0
		while [ "$(parts_of "$d")" = "$d" ] && [ $t -lt 3 ] && [ "$DRY" != 1 ]; do sleep 1; t=$((t + 1)); done
		if [ "$(cat "$SYS/block/$d/size" 2>/dev/null || echo 1)" = 0 ]; then
			log "  $d: no medium (a card reader with no card?)"
			continue
		fi
		for p in $(parts_of "$d"); do mount_part "$p"; done
	done
}
# Unmount what is no longer there (or everything, for eject)
umount_gone() {
	[ -f "$STATE.mounts" ] || return 0
	keep=
	while read -r _ part dir fs; do
		if [ "$1" != all ] && [ -e "$SYS/block/${part%%[0-9]*}" ]; then
			keep="$keep
mount $part $dir $fs"
			continue
		fi
		if [ "$1" = all ]; then
			act sync
			if ! act umount "$dir"; then # busy: a file still open on it
				log "  $part is busy: left mounted"
				keep="$keep
mount $part $dir $fs"
				continue
			fi
		else
			act umount -l "$dir" # already gone: nothing to flush
		fi
		act rmdir "$dir"
		log "  unmounted $part"
	done < "$STATE.mounts"
	# one line each, newline-terminated: read skips a last line without one
	printf '%s\n' "$keep" | sed '/^$/d' > "$STATE.mounts"
}

# ---- network --------------------------------------------------------------
#
# $ETH_CONF, optional (shell syntax):
#   ETH_IP=192.168.1.50  ETH_MASK=255.255.255.0  ETH_GW=192.168.1.1
#   ETH_DNS="1.1.1.1 8.8.8.8"   a static address instead of DHCP
#   ETH_SERVICES=1              also start the web manager (port 80, no login)
#   ETH_SSH=0                   no SSH on this network (on by default: keys only)

# A conf file as written on a PC: Windows line ends and Notepad's byte order
# mark dropped (a \r would end up in the network's name or password)
conf_text() { tr -d '\r' < "$1" 2>/dev/null | sed "1s/^$(printf '\357\273\277')//"; }
source_conf() { [ -f "$1" ] && eval "$(conf_text "$1")"; }

eth_conf() {
	ETH_IP= ETH_MASK=255.255.255.0 ETH_GW= ETH_DNS= ETH_SERVICES=0 ETH_SSH=1
	source_conf "$ETH_CONF"
}

# ---- WiFi -----------------------------------------------------------------
#
# $WIFI_CONF (shell syntax; quote values with spaces or symbols):
#   WIFI_SSID='Mi red'   WIFI_PSK='la clave'   (no WIFI_PSK: an open network)
#   WIFI_HIDDEN=1               the network does not broadcast its name
#   WIFI_COUNTRY=CL             regulatory country (channels 12-13...)
#   WIFI_IP= WIFI_MASK= WIFI_GW= WIFI_DNS=   a static address instead of DHCP
#   WIFI_SERVICES=1             also start the web manager
#   WIFI_SSH=0                  no SSH on this network (on by default: keys only)
# Several networks, WPA-Enterprise...: a whole wpa_supplicant.conf in $WPA_CONF
# is used as it is instead.

wifi_conf() {
	WIFI_SSID= WIFI_PSK= WIFI_HIDDEN=0 WIFI_COUNTRY= WIFI_SERVICES=0 WIFI_SSH=1
	WIFI_IP= WIFI_MASK=255.255.255.0 WIFI_GW= WIFI_DNS=
	source_conf "$WIFI_CONF"
}
is_wifi() { [ -d "$SYS/class/net/$1/wireless" ] || [ -e "$SYS/class/net/$1/phy80211" ]; }
wpa_cmd() {
	command -v wpa_supplicant 2>/dev/null && return 0
	for b in $BINDIRS; do [ -x "$b/wpa_supplicant" ] && { echo "$b/wpa_supplicant"; return 0; }; done
	return 1
}
# The SSID as hex: any name works, quotes and all
hexof() { printf %s "$1" | od -An -tx1 | tr -d ' \n'; }
wpa_conf_for() { # wpa_supplicant.conf from $WIFI_CONF, readable by root only
	c=$TMP/wpa_supplicant.$1.conf
	(umask 077; {
		echo "ctrl_interface=$TMP/wpa_supplicant"
		[ -n "$WIFI_COUNTRY" ] && echo "country=$WIFI_COUNTRY"
		[ -n "$WIFI_SSID" ] || exit 0
		echo "network={"
		echo "	ssid=$(hexof "$WIFI_SSID")"
		[ "$WIFI_HIDDEN" = 1 ] && echo "	scan_ssid=1"
		if [ -z "$WIFI_PSK" ]; then echo "	key_mgmt=NONE"
		elif [ ${#WIFI_PSK} = 64 ] && ! echo "$WIFI_PSK" | grep -q '[^0-9a-fA-F]'; then echo "	psk=$WIFI_PSK"
		else echo "	psk=\"$WIFI_PSK\""
		fi
		echo "}"
	} > "$c")
	echo "$c"
}
# Joins the network; the address comes after, as on Ethernet
# (the network the Quick Menu sets is in $WIFI_CONF, so that one comes first).
# With no network set, wpa_supplicant still runs, for the Quick Menu's scan;
# returns 1 then: no address to ask for yet.
wifi_join() {
	if [ -n "$WIFI_SSID" ]; then conf=; ssid=$WIFI_SSID
	elif [ -f "$WPA_CONF" ]; then conf=$WPA_CONF; ssid="(wpa_supplicant.conf)"
	else conf=; ssid=
		log "  $1: WiFi, but no network set: pick one in the Quick Menu (Network), or write WIFI_SSID and WIFI_PSK in $WIFI_CONF"
	fi
	echo "$ssid" > "$TMP/wifi.$1"
	if w=$(wpa_cmd); then
		[ -n "$conf" ] || conf=$(wpa_conf_for "$1")
		[ -n "$ssid" ] && log "  $1: joining $ssid"
		# nl80211 first, the old wireless extensions for vendor drivers
		act "$w" -B -i "$1" -c "$conf" -P "$TMP/wpa_supplicant.$1.pid" -D nl80211,wext
		[ -n "$ssid" ]
	elif [ -z "$ssid" ]; then
		log "  $1: no wpa_supplicant on the console: no scans either"
		return 1
	elif [ -z "$WIFI_PSK" ] && [ -z "$conf" ] && command -v iwconfig >/dev/null 2>&1; then
		log "  $1: open network $ssid (iwconfig, no wpa_supplicant)"
		act iwconfig "$1" essid "$WIFI_SSID"
	else
		log "  $1: no wpa_supplicant on the console (put one in /userdata/Profile/bin)"
		return 1
	fi
}

# The network interfaces that belong to a USB device
ifaces_of() {
	for n in "$SYS"/class/net/*; do
		[ -e "$n/device" ] || continue
		case "$(readlink -f "$n/device" 2>/dev/null)" in
			*/"$1"/*|*/"$1":*) echo "${n##*/}";;
		esac
	done
}

# A DHCP client: busybox's udhcpc, as an applet or a command
udhcpc_cmd() {
	if command -v udhcpc >/dev/null 2>&1; then echo udhcpc; return; fi
	for bb in busybox /usr/sbin/busybox-udhcpd; do
		"$bb" --list 2>/dev/null | grep -qx udhcpc && { echo "$bb udhcpc"; return; }
	done
	return 1
}

resolv() { # nameservers into /tmp/resolv.conf (/etc/resolv.conf links there)
	[ -n "$1" ] || return 0
	log "  DNS: $1"
	[ "$DRY" = 1 ] && return 0
	for ns in $1; do echo "nameserver $ns"; done > "$TMP/resolv.conf"
}

net_up() { # an interface of a USB device: address, route, DNS
	eth_conf
	act ifconfig "$1" up
	if is_wifi "$1"; then
		# the WiFi settings in the Ethernet names, for what follows
		wifi_conf
		ETH_IP=$WIFI_IP ETH_MASK=$WIFI_MASK ETH_GW=$WIFI_GW ETH_DNS=$WIFI_DNS ETH_SERVICES=$WIFI_SERVICES ETH_SSH=$WIFI_SSH
		if ! wifi_join "$1"; then # no network to join: no address to ask for
			echo "net $1" >> "$STATE.net"
			return
		fi
	fi
	net_addr "$1"
	echo "net $1" >> "$STATE.net"
	if [ "$ETH_SERVICES" = 1 ] && [ -x "$WEBMAN" ] && ! pidof miaui-web-manager >/dev/null 2>&1; then
		log "  web manager on (ETH_SERVICES=1)"
		[ "$DRY" = 1 ] || (trap - HUP PIPE; exec "$WEBMAN" > /dev/null 2>&1 < /dev/null) &
	fi
	ssh_up
}
# SSH on the LAN with keys only (dropbear -s: no password logins, so the
# stock root password is no use from the network), when a key is installed.
# usbnet.sh stops dropbear when the port leaves the network modes; this one
# stays until the next mode change. ETH_SSH=0 / WIFI_SSH=0 turn it off.
SSH_KEYS=${USBHOST_SSH_KEYS:-/userdata/Profile/.ssh/authorized_keys}
ssh_up() {
	[ "$ETH_SSH" = 0 ] && return 0
	[ -s "$SSH_KEYS" ] || return 0
	pidof dropbear >/dev/null 2>&1 && return 0
	command -v dropbear >/dev/null 2>&1 || return 0
	K=/etc/dropbear/dropbear
	log "  SSH on (keys only: $SSH_KEYS)"
	if [ -f ${K}_ed25519_host_key ] && [ -f ${K}_ecdsa_host_key ]; then
		act dropbear -s -r ${K}_ed25519_host_key -r ${K}_ecdsa_host_key -p 22
	else
		act dropbear -s -R -p 22
	fi
}
net_addr() { # a static address, or udhcpc (the $ETH_* in use: Ethernet's or WiFi's)
	if [ -n "$ETH_IP" ]; then
		log "  $1: static $ETH_IP/$ETH_MASK (from $ETH_CONF)"
		act ifconfig "$1" "$ETH_IP" netmask "$ETH_MASK" up
		[ -n "$ETH_GW" ] && act route add default gw "$ETH_GW" dev "$1"
		resolv "$ETH_DNS"
	elif c=$(udhcpc_cmd); then
		# in the background until it gets a lease, and renewing it after;
		# its events come back to this script (dhcp_event)
		act $c -i "$1" -b -t 5 -T 3 -A 20 -p "$TMP/udhcpc.$1.pid" -s "$SELF" -x hostname:rg35xx
	else
		log "  $1: no DHCP client (udhcpc) on the console: set a static address in $ETH_CONF / $WIFI_CONF"
	fi
}

# ---- WiFi from the Quick Menu ---------------------------------------------

wifi_ifaces() { # the WiFi interfaces up now
	for f in "$TMP"/wifi.*; do
		[ -f "$f" ] || continue
		i=${f##*/wifi.}
		[ -e "$SYS/class/net/$i" ] && echo "$i"
	done
}
ctrl_dir() { # wpa_supplicant's control sockets, as its conf sets them
	c=$(sed -n 's/^ctrl_interface=\(DIR=\)\{0,1\}\([^ ]*\).*/\2/p' "$1" 2>/dev/null | head -n 1)
	echo "${c:-$TMP/wpa_supplicant}"
}
running_conf() { # the conf the interface's wpa_supplicant was started with
	if [ -f "$TMP/wpa_supplicant.$1.conf" ]; then echo "$TMP/wpa_supplicant.$1.conf"; else echo "$WPA_CONF"; fi
}
wpa_cli_cmd() {
	command -v wpa_cli 2>/dev/null && return 0
	for b in $BINDIRS; do [ -x "$b/wpa_cli" ] && { echo "$b/wpa_cli"; return 0; }; done
	return 1
}

# wifi-scan: the networks around, wpa_cli's scan_results into $TMP/wifi-scan
# (bssid, frequency, signal, flags, ssid; tab-separated, a header first)
wifi_scan() {
	i=$(wifi_ifaces | head -n 1)
	[ -n "$i" ] || { log "wifi-scan: no WiFi interface"; return 2; }
	c=$(wpa_cli_cmd) || { log "wifi-scan: no wpa_cli"; return 3; }
	d=$(ctrl_dir "$(running_conf "$i")")
	log "wifi-scan on $i"
	"$c" -p "$d" -i "$i" scan >/dev/null 2>&1 || { log "  wpa_supplicant not answering on $i"; return 4; }
	sleep "${USBHOST_SCAN_WAIT:-4}"
	"$c" -p "$d" -i "$i" scan_results > "$TMP/wifi-scan.new" 2>/dev/null || return 4
	mv -f "$TMP/wifi-scan.new" "$TMP/wifi-scan"
	log "  $(($(wc -l < "$TMP/wifi-scan") - 1)) networks"
}

# a value in single quotes, for $WIFI_CONF ('\'' inside)
quote() { printf "'%s'" "$(printf %s "$1" | sed "s/'/'\\\\''/g")"; }

# wifi-set: the network the Quick Menu picked ($WIFI_NEW_SSID, $WIFI_NEW_PSK,
# $WIFI_NEW_HIDDEN: in the environment, not on a command line ps shows) into
# $WIFI_CONF, keeping its other lines; then each WiFi interface joins it
wifi_set() {
	[ -n "$WIFI_NEW_SSID" ] || { log "wifi-set: no SSID"; return 1; }
	log "wifi-set: $WIFI_NEW_SSID"
	mkdir -p "$(dirname "$WIFI_CONF")"
	(umask 077; {
		conf_text "$WIFI_CONF" | grep -vE '^[[:space:]]*(WIFI_SSID|WIFI_PSK|WIFI_HIDDEN)='
		echo "WIFI_SSID=$(quote "$WIFI_NEW_SSID")"
		[ -n "$WIFI_NEW_PSK" ] && echo "WIFI_PSK=$(quote "$WIFI_NEW_PSK")"
		if [ "$WIFI_NEW_HIDDEN" = 1 ]; then echo "WIFI_HIDDEN=1"; fi
	} > "$WIFI_CONF.new") && mv -f "$WIFI_CONF.new" "$WIFI_CONF"
	sync
	for i in $(wifi_ifaces); do wifi_restart "$i"; done
	write_state
}
# wpa_supplicant again, on the new network; DHCP asked again at once
wifi_restart() {
	pid=$(cat "$TMP/wpa_supplicant.$1.pid" 2>/dev/null)
	if [ -n "$pid" ]; then
		act kill "$pid"
		t=0; while [ $t -lt 3 ] && kill -0 "$pid" 2>/dev/null; do sleep 1; t=$((t + 1)); done
	fi
	rm -f "$TMP/wpa_supplicant.$1.pid"
	eth_conf; wifi_conf
	ETH_IP=$WIFI_IP ETH_MASK=$WIFI_MASK ETH_GW=$WIFI_GW ETH_DNS=$WIFI_DNS ETH_SERVICES=$WIFI_SERVICES ETH_SSH=$WIFI_SSH
	wifi_join "$1" || return 0
	dpid=$(cat "$TMP/udhcpc.$1.pid" 2>/dev/null)
	if [ -n "$dpid" ] && { [ "$DRY" = 1 ] || kill -0 "$dpid" 2>/dev/null; }; then
		act kill -USR1 "$dpid" # renew: ask now
	else
		net_addr "$1"
	fi
}
net_check() { # waits a little for the device's interface to appear
	t=0
	while [ $t -lt 5 ]; do
		ifs=$(ifaces_of "$1")
		[ -n "$ifs" ] && break
		sleep 1; t=$((t + 1))
	done
	for i in $ifs; do
		case $i in p2p*) continue;; esac # WiFi Direct twin of a Realtek wlan0
		log "  network interface $i"
		net_up "$i"
	done
}
# Interfaces gone (or all, when the port leaves host mode): their DHCP
# client stops; the kernel already dropped their address and routes
net_gone() {
	[ -f "$STATE.net" ] || return 0
	keep=
	while read -r _ i; do
		if [ "$1" != all ] && [ -e "$SYS/class/net/$i" ]; then
			keep="$keep
net $i"
			continue
		fi
		for p in udhcpc wpa_supplicant; do
			pid=$(cat "$TMP/$p.$i.pid" 2>/dev/null)
			[ -n "$pid" ] && act kill "$pid"
			rm -f "$TMP/$p.$i.pid"
		done
		rm -f "$TMP/wpa_supplicant.$i.conf" "$TMP/wifi.$i"
		log "  $i gone"
	done < "$STATE.net"
	printf '%s\n' "$keep" | sed '/^$/d' > "$STATE.net"
}
ip_of() { # an interface's IPv4 address, if it has one: busybox's ifconfig
	# says "inet addr:1.2.3.4", net-tools' (MiaUI 3's) "inet 1.2.3.4  netmask"
	ifconfig "$1" 2>/dev/null | sed -n 's/.*inet \(addr:\)\{0,1\}\([0-9.]*\).*/\2/p' | head -n 1
}

# udhcpc's hook: this script, called with the event and its variables
# ($interface, $ip, $subnet, $router, $dns)
dhcp_event() {
	case "$1" in
	deconfig)
		log "dhcp $interface: deconfig"
		act ifconfig "$interface" 0.0.0.0
		;;
	bound|renew)
		log "dhcp $interface: $1 $ip/$subnet router ${router:-none}"
		act ifconfig "$interface" "$ip" netmask "${subnet:-255.255.255.0}" up
		if [ -n "$router" ]; then
			[ "$DRY" = 1 ] || while route del default dev "$interface" 2>/dev/null; do :; done
			for gw in $router; do act route add default gw "$gw" dev "$interface"; break; done
		fi
		resolv "$dns"
		# a network joined after the dongle came (the Quick Menu's) has SSH too
		eth_conf
		if is_wifi "$interface"; then wifi_conf; ETH_SSH=$WIFI_SSH; fi
		ssh_up
		;;
	leasefail|nak) log "dhcp $interface: $1 (no DHCP server answering yet)" ;;
	esac
}

# ---- devices --------------------------------------------------------------

handle() { # a device just seen
	d=$SYS/bus/usb/devices/$1
	cls=$(classes "$1")
	name=$(echo "$(attr "$d" manufacturer) $(attr "$d" product)" | sed 's/^ *//;s/ *$//')
	log "plugged: $1 $(attr "$d" idVendor):$(attr "$d" idProduct) classes [$cls] \"$name\" (${d##*/}, $(attr "$d" speed) Mb/s, $(attr "$d" bMaxPower))"
	if [ -n "$(xinput_ifaces "$1")" ]; then
		[ -d "$SYS/bus/usb/drivers/xpad" ] || load_mods xpad
		xpad_bind "$1"
		return
	fi
	for c in $cls; do
		case $c in
			08) mount_storage "$1";;
			01) load_usb_audio;;
			03) load_hid && log "  HID: the kernel's own driver (pads: /dev/input/event*)";;
			02|0a) log "  CDC: cdc-acm is built in (/dev/ttyACM*)";;
			09) ;;
			e0) log "  Bluetooth: no Bluetooth stack on MiaUI (pads: use a 2.4 GHz USB receiver)";;
			ff) ;;
			*) log "  class $c: nothing to do";;
		esac
	done
	# a WiFi dongle or other device no built-in driver took: its module
	case " $cls" in *" ff"*|*" e0"*|*" 02"*|*" 0a"*)
		claimed "$1" || load_driver "$1" || log "  no driver took it, and no module in $MODDIRS names it";;
	esac
	# a network adapter shows as vendor (ff) or CDC (02/0a): whatever it is,
	# what counts is the interface it brings
	case " $cls" in *" ff"*|*" 02"*|*" 0a"*|*" e0"*) net_check "$1";; esac
}

write_state() {
	{
		for n in $(devices); do
			d=$SYS/bus/usb/devices/$n
			echo "dev $n $(attr "$d" idVendor):$(attr "$d" idProduct) $(classes "$n" | tr ' ' ,) $(attr "$d" product)"
		done
		cat "$STATE.mounts" 2>/dev/null
		[ -f "$STATE.net" ] && while read -r _ i; do
			echo "net $i $(ip_of "$i")"
			[ -f "$TMP/wifi.$i" ] && echo "wifi $i $(cat "$TMP/wifi.$i")"
		done < "$STATE.net"
	} > "$STATE.new"
	mv -f "$STATE.new" "$STATE"
}

pass() { # one look at the port; returns 0 if something changed
	if ! port_is_host; then
		[ -s "$STATE.mounts" ] && { log "port in device mode ($(cat "$MODE_FILE")): unmounting"; umount_gone all; }
		[ -s "$STATE.net" ] && net_gone all
		: > "$SEEN"
		[ -s "$STATE" ] && { : > "$STATE"; return 0; }
		return 1
	fi
	now=$(devices | sort)
	old=$(cat "$SEEN" 2>/dev/null)
	[ "$now" = "$old" ] && return 1
	for n in $now; do
		echo "$old" | grep -qx "$n" || handle "$n"
	done
	for n in $old; do
		echo "$now" | grep -qx "$n" || log "unplugged: $n"
	done
	umount_gone
	net_gone
	echo "$now" > "$SEEN"
	write_state
	return 0
}

fw_path() { # firmware that drivers ask for: also from the SD
	p=$SYS/module/firmware_class/parameters/path
	[ -d "$FW_DIR" ] && [ -e "$p" ] || return 0
	log "firmware path: $FW_DIR"
	if [ "$DRY" = 1 ]; then log "\$ echo $FW_DIR > $p"; else echo "$FW_DIR" > "$p"; fi
}

kick() { # once at start: a device plugged in before boot may need it
	port_is_host || return
	[ -n "$(devices)" ] && return
	[ -w "$MON/config/run" ] || [ "$DRY" = 1 ] || return
	log "nothing enumerated at start: cycling VBUS once (monitor run=2)"
	if [ "$DRY" = 1 ]; then log "\$ echo 2 > $MON/config/run"; else echo 2 > "$MON/config/run"; fi
}

case "${1:-run}" in
run)
	log "start (mnt $MNT, kick $KICK, dry $DRY)"
	: > "$SEEN"; : > "$STATE.mounts"; : > "$STATE.net"
	fw_path
	[ "$KICK" = 1 ] && kick
	# stopped (shutdown, S09usbhost restart): no wpa_supplicant or udhcpc left
	# behind for the next one to start again
	trap 'umount_gone all; net_gone all; write_state; log stop; exit 0' INT TERM
	# started from an init script: the end of that session (HUP) or a closed
	# console (PIPE) must not end it. Logged, to see whether that happens.
	trap 'log "SIGHUP ignored"' HUP
	trap 'log "SIGPIPE ignored"' PIPE
	exec </dev/null >>"$LOG" 2>&1
	ticks=0
	while :; do
		pass
		# a DHCP lease arrives after the plug: the state's IP follows it
		ticks=$((ticks + 1)); [ $((ticks % 5)) = 0 ] && [ -s "$STATE.net" ] && write_state
		[ $((ticks % 300)) = 0 ] && log "alive (pid $$)" # every 5 min, so a stop shows in the log
		sleep 1
	done
	;;
once) pass; true ;;
eject)
	log "eject"
	umount_gone all
	write_state
	;;
status) cat "$STATE" 2>/dev/null ;;
udev) udev_up ;;
wifi-scan) wifi_scan ;;
wifi-set) wifi_set ;;
deconfig|bound|renew|leasefail|nak) dhcp_event "$1" ;; # from udhcpc
*) echo "usage: $0 [run|once|eject|status|wifi-scan|wifi-set]" >&2; exit 1 ;;
esac
