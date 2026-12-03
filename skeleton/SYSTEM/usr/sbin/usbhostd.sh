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
LOG=$TMP/usbhostd.log
STATE=$TMP/usbhost.state
SEEN=$TMP/usbhost.seen # bus ids handled, so each device is handled once
MON=$SYS/monitor/usb_port
MODE_FILE=$TMP/usb_mode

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
}

write_state() {
	{
		for n in $(devices); do
			d=$SYS/bus/usb/devices/$n
			echo "dev $n $(attr "$d" idVendor):$(attr "$d" idProduct) $(classes "$n" | tr ' ' ,) $(attr "$d" product)"
		done
		cat "$STATE.mounts" 2>/dev/null
	} > "$STATE.new"
	mv -f "$STATE.new" "$STATE"
}

pass() { # one look at the port; returns 0 if something changed
	if ! port_is_host; then
		[ -s "$STATE.mounts" ] && { log "port in device mode ($(cat "$MODE_FILE")): unmounting"; umount_gone all; }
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
	: > "$SEEN"; : > "$STATE.mounts"
	[ "$KICK" = 1 ] && kick
	trap 'umount_gone all; write_state; log stop; exit 0' INT TERM
	while :; do pass; sleep 1; done
	;;
once) pass; true ;;
eject)
	log "eject"
	umount_gone all
	write_state
	;;
status) cat "$STATE" 2>/dev/null ;;
*) echo "usage: $0 [run|once|eject|status]" >&2; exit 1 ;;
esac
