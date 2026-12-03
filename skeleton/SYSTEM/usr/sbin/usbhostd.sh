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
#   03 HID, 02/0a CDC, 09 hub: built into the kernel, only logged
#   e0 Bluetooth, ff vendor (WiFi...): logged, nothing loaded yet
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
# State for minui and tools: $STATE, "dev <bus id> <vid:pid> <classes> <name>"
# and "mount <partition> <dir> <fs>" lines, rewritten on every change.
# Log: /tmp/usbhostd.log. Nothing is written to the SD card.
#
#   usbhostd.sh          the daemon (S09usbhost starts it)
#   usbhostd.sh once     one pass, then exit
#   usbhostd.sh eject    unmount every USB partition (sync first)
#   usbhostd.sh status   the state file
#
# Testing off the console: USBHOST_SYS / USBHOST_DEV / USBHOST_TMP point at
# a fake tree, USBHOST_DRY=1 logs mount/insmod/mknod/sysfs writes instead of
# doing them (reads still happen).

SYS=${USBHOST_SYS:-/sys}
DEV=${USBHOST_DEV:-/dev}
TMP=${USBHOST_TMP:-/tmp}
DRY=${USBHOST_DRY:-0}
KICK=${USBHOST_KICK:-1}
MNT=${USBHOST_MNT:-$TMP/usb}
MODDIRS=${USBHOST_MODDIRS:-"/lib/modules/$(uname -r) /lib/modules /userdata/Profile/modules"}
ETH_CONF=${USBHOST_ETH_CONF:-/userdata/Profile/ethernet.conf}
LOG=$TMP/usbhostd.log
STATE=$TMP/usbhost.state
SEEN=$TMP/usbhost.seen # bus ids handled, so each device is handled once
MON=$SYS/monitor/usb_port
MODE_FILE=$TMP/usb_mode
SELF=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
WEBMAN=$(dirname "$SELF")/miaui-web-manager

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
mount_part() {
	dir=$MNT/$1
	grep -q " $dir " /proc/mounts 2>/dev/null && return 0
	node=$(devnode "$1")
	act mkdir -p "$dir"
	for fs in vfat exfat ntfs; do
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
	log "  $1: no filesystem we know (vfat, exfat, ntfs)"
	act rmdir "$dir"
	return 1
}
mount_storage() { # waits a little for the SCSI disk to show up
	t=0
	while [ $t -lt 10 ]; do
		disks=$(disks_of "$1")
		[ -n "$disks" ] && break
		sleep 1; t=$((t + 1))
	done
	[ -z "$disks" ] && { log "  no block device appeared for $1"; return 1; }
	for d in $disks; do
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

eth_conf() {
	ETH_IP= ETH_MASK=255.255.255.0 ETH_GW= ETH_DNS= ETH_SERVICES=0
	[ -f "$ETH_CONF" ] && . "$ETH_CONF"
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
		log "  $1: no DHCP client (udhcpc) on the console: set ETH_IP in $ETH_CONF"
	fi
	echo "net $1" >> "$STATE.net"
	if [ "$ETH_SERVICES" = 1 ] && [ -x "$WEBMAN" ] && ! pidof miaui-web-manager >/dev/null 2>&1; then
		log "  web manager on (ETH_SERVICES=1)"
		[ "$DRY" = 1 ] || (trap - HUP PIPE; exec "$WEBMAN" > /dev/null 2>&1 < /dev/null) &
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
		pid=$(cat "$TMP/udhcpc.$i.pid" 2>/dev/null)
		[ -n "$pid" ] && act kill "$pid"
		rm -f "$TMP/udhcpc.$i.pid"
		log "  $i gone"
	done < "$STATE.net"
	printf '%s\n' "$keep" | sed '/^$/d' > "$STATE.net"
}
ip_of() { # an interface's IPv4 address, if it has one
	ifconfig "$1" 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p' | head -n 1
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
	for c in $cls; do
		case $c in
			08) mount_storage "$1";;
			01) load_usb_audio;;
			03) log "  HID: the kernel's own driver (pads: /dev/input/js*, event*)";;
			02|0a) log "  CDC: cdc-acm is built in (/dev/ttyACM*)";;
			09) ;;
			e0) log "  Bluetooth: btusb is not in this kernel";;
			ff) log "  vendor class (WiFi dongles, some pads): nothing loaded";;
			*) log "  class $c: nothing to do";;
		esac
	done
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
		[ -f "$STATE.net" ] && while read -r _ i; do echo "net $i $(ip_of "$i")"; done < "$STATE.net"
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
	[ "$KICK" = 1 ] && kick
	trap 'umount_gone all; write_state; log stop; exit 0' INT TERM
	n=0
	while :; do
		pass
		# a DHCP lease arrives after the plug: the state's IP follows it
		n=$((n + 1)); [ $((n % 5)) = 0 ] && [ -s "$STATE.net" ] && write_state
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
deconfig|bound|renew|leasefail|nak) dhcp_event "$1" ;; # from udhcpc
*) echo "usage: $0 [run|once|eject|status]" >&2; exit 1 ;;
esac
