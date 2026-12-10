#!/bin/sh
# USB Diag.pak: one report on what the USB port, the kernel and the audio
# hardware can do, to plan host mode (pads, USB sticks, MIDI, USB audio, USB
# WiFi, USB Bluetooth). Read-only: it writes nothing under /sys and loads no module.
#
#   1. Run it with nothing plugged into the USB port (the DC port may charge).
#   2. When the screen says so, plug the USB device in (an OTG adapter, then
#      the pad, stick or MIDI controller). It watches for PLUG_WAIT seconds.
#   3. The report is $OUT, on the SD card's userdata partition: open it on
#      the PC, or adb pull it.
#
# Testing off the console: DIAG_ROOT points every path at a fake tree,
# DIAG_OUT at the report, PLUG_WAIT at the wait (0 skips the plug test).

R=${DIAG_ROOT:-}
OUT=${DIAG_OUT:-$R/userdata/usb-diag.txt}
PLUG_WAIT=${PLUG_WAIT:-40}
MSG=$R/opt/minui/bin/msg.elf
MON=$R/sys/monitor/usb_port

say() { [ -x "$MSG" ] && "$MSG" --info "title=USB Diag" "text=$1" "delay=${2:-2}" >/dev/null 2>&1; return 0; }

sec() { echo; echo "===== $* ====="; }
run() { echo "\$ $*"; "$@" 2>&1; echo; }
dump() { # every readable file under $1 (one level deep): name = value
	for f in "$1"/*; do
		[ -f "$f" ] && [ -r "$f" ] || continue
		printf '%s = %s\n' "${f##*/}" "$(head -c 300 "$f" 2>/dev/null | tr '\n\0' '  ')"
	done
}
hex() { # a device-tree property as hex words
	od -An -tx1 "$1" 2>/dev/null | tr -s ' \n' ' '
	echo
}
usb_devices() {
	for d in "$R"/sys/bus/usb/devices/*; do
		[ -e "$d/idVendor" ] || continue
		echo "$(basename "$d"): $(cat "$d/idVendor"):$(cat "$d/idProduct") class=$(cat "$d/bDeviceClass" 2>/dev/null)" \
			"speed=$(cat "$d/speed" 2>/dev/null) maxpower=$(cat "$d/bMaxPower" 2>/dev/null)" \
			"\"$(cat "$d/manufacturer" 2>/dev/null) $(cat "$d/product" 2>/dev/null)\""
		for i in "$d"/*:*; do
			[ -e "$i/bInterfaceClass" ] || continue
			drv=$(readlink "$i/driver" 2>/dev/null); drv=${drv##*/}
			echo "    $(basename "$i"): class=$(cat "$i/bInterfaceClass") sub=$(cat "$i/bInterfaceSubClass")" \
				"proto=$(cat "$i/bInterfaceProtocol") driver=${drv:-none}"
		done
	done
}
snapshot() { # what changes when a device is plugged in
	sec "USB monitor status"; dump "$MON/status"
	sec "USB monitor config"; dump "$MON/config"
	sec "USB devices (sysfs)"; usb_devices
	sec "/dev/bus/usb, /dev/snd, /dev/input"
	ls -lR "$R/dev/bus/usb" 2>&1 | head -40
	ls -l "$R/dev/snd" "$R/dev/input" 2>&1
	sec "/proc/bus/input/devices"; cat "$R/proc/bus/input/devices" 2>&1
	sec "/proc/asound"; cat "$R/proc/asound/cards" "$R/proc/asound/pcm" 2>&1
	ls "$R/proc/asound" 2>&1
	sec "mounts (usb/sd)"; grep -E '/dev/sd|/media|/mnt' "$R/proc/mounts" 2>&1
	sec "power supplies"
	for p in "$R"/sys/class/power_supply/*; do
		[ -d "$p" ] || continue
		echo "-- ${p##*/}"; grep -E 'ONLINE|VOLTAGE_NOW|CURRENT_NOW|STATUS|CAPACITY=' "$p/uevent" 2>/dev/null
	done
}

say "Desconecta todo del puerto USB.\nEl diagnostico empieza en 5 s." 5
mkdir -p "$(dirname "$OUT")"
exec 3>&1 >"$OUT" 2>&1

echo "USB Diag $(date '+%Y-%m-%d %H:%M:%S')"

sec "1. kernel"
run cat "$R/proc/version"
run cat "$R/proc/cmdline"
run uptime
run cat "$R/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq" "$R/sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq"

sec "2. device tree: USB monitor and VBUS enable GPIO"
# the console boots its own kernel.dtb, not the public tree's dts
for n in $(find "$R/proc/device-tree/" -type d \( -name 'monitor*' -o -name 'usb@*' \) 2>/dev/null); do
	echo "-- ${n#$R/proc/device-tree/}"
	for p in "$n"/*; do
		[ -f "$p" ] || continue
		case "${p##*/}" in
			compatible|vbus-src|vbus-regulator|avdd-regulator|status) echo "${p##*/} = $(tr '\0' ' ' < "$p")";;
			*) echo "${p##*/} = $(hex "$p")";;
		esac
	done
done
echo "-- every vbus/otg/idpin property:"
find "$R/proc/device-tree/" \( -iname '*vbus*' -o -iname '*otg*' -o -iname '*idpin*' \) 2>/dev/null | while read -r p; do
	[ -f "$p" ] && echo "${p#$R/proc/device-tree/} = $(hex "$p")"
done

sec "3. port mode"
run cat "$R/tmp/usb_mode"
dump "$R/sys/class/android_usb/android0"

sec "4. kernel features (built in: kallsyms; modules: lsmod and /lib/modules)"
for s in snd_usb_audio usb_audio_probe snd_usbmidi_create snd_rawmidi_new snd_seq_create_kernel_client \
	usb_stor_probe1 uas_probe xpad_probe hid_probe joydev_connect uinput_init hidraw_init \
	usbnet_probe acm_probe usb_serial_probe cfg80211_init rtw_drv_entry btusb_probe \
	exfat_fill_super ntfs_fill_super vfat_fill_super; do
	n=$(grep -cE " ${s}([[:space:]]|$)" "$R/proc/kallsyms" 2>/dev/null) # built-in or [module]
	echo "$s: ${n:-?}"
done
run cat "$R/proc/modules"
echo "-- .ko files on the root:"
find "$R/lib/modules" "$R/usr/lib/modules" -name '*.ko' 2>/dev/null | head -80
run cat "$R/proc/filesystems"
echo "-- /sys/module (built-in USB, sound and input drivers have a folder here):"
ls "$R/sys/module" 2>&1 | grep -iE 'usb|snd|hid|xpad|joy|uinput|storage|uas|acm|serial|8188|8192|8723|bt|rtl|cfg80211' | tr '\n' ' '; echo

sec "4b. network: DHCP client and interfaces"
echo "udhcpc in PATH: $(command -v udhcpc || echo no)"
for bb in busybox /usr/sbin/busybox-udhcpd; do
	echo "$bb applets with dhcp: $("$bb" --list 2>/dev/null | grep -i dhcp | tr '\n' ' ')"
done
run ifconfig -a
run ls -l "$R/etc/resolv.conf"

sec "4c. WiFi and Bluetooth userspace, firmware, rfkill"
for t in wpa_supplicant wpa_cli iw iwconfig iwlist hostapd bluetoothd bluetoothctl hciconfig hcitool hciattach btmgmt rfkill; do
	echo "$t: $(command -v "$t" || echo no)"
done
echo "firmware_class path = $(cat "$R/sys/module/firmware_class/parameters/path" 2>/dev/null || echo '(no parameter)')"
echo "-- firmware dirs:"
ls -R "$R/lib/firmware" "$R/vendor/firmware" "$R/system/etc/firmware" 2>&1 | head -40
echo "-- rfkill:"
for k in "$R"/sys/class/rfkill/*; do
	[ -d "$k" ] && echo "${k##*/}: name=$(cat "$k/name") type=$(cat "$k/type") state=$(cat "$k/state" 2>/dev/null)"
done
echo "-- bluetooth / wireless in sysfs:"
ls "$R/sys/class/bluetooth" "$R/sys/class/ieee80211" 2>&1
for s in btusb_probe download_patch hci_register_dev hidp_connection_add rfcomm_init rtw_drv_entry; do
	echo "$s: $(grep -cE " ${s}([[:space:]]|$)" "$R/proc/kallsyms" 2>/dev/null)"
done
echo "-- wifi .ko next to the system:"
find "$R/" -xdev \( -name '8188eu.ko' -o -name '8723bu.ko' -o -name '8192cu.ko' -o -name 'rt2800usb.ko' -o -name 'btusb.ko' \) 2>/dev/null | head
echo "-- USB input .ko (MiaUI 3 builds them as modules) and what is loaded:"
find "$R/" -xdev \( -name 'hid.ko' -o -name 'usbhid.ko' -o -name 'hid-generic.ko' -o -name 'xpad.ko' -o -name 'joydev.ko' -o -name 'ff-memless.ko' \) 2>/dev/null | head
for m in hid usbhid hid_generic xpad joydev cfg80211 mac80211; do [ -d "$R/sys/module/$m" ] && echo "  $m: loaded or built in" || echo "  $m: no"; done

sec "4d. SDL2 (pads plugged after start: inotify, since udevd is not running)"
for l in "$R"/usr/lib/libSDL2* "$R"/lib/libSDL2*; do
	[ -e "$l" ] || continue
	t=$(readlink "$l"); echo "${l##*/}${t:+ -> $t}  inotify: $(grep -c inotify_init "$l" 2>/dev/null)  udev hint: $(grep -c SDL_JOYSTICK_DISABLE_UDEV "$l" 2>/dev/null)"
done

sec "5. audio hardware"
run aplay -l
run arecord -l
run amixer
run cat "$R/sys/class/volume/value"
run cat "$R/sys/class/switch/h2w/state" "$R/sys/class/switch/hdmi/state"

sec "6. before plugging in (nothing on the USB port)"
snapshot
DMESG_BEFORE=$(dmesg 2>/dev/null | wc -l)

if [ "$PLUG_WAIT" -gt 0 ]; then
	say "Conecta AHORA el dispositivo USB\n(con el adaptador OTG).\nTienes $PLUG_WAIT segundos." 4
	sec "7. watching for $PLUG_WAIT s (once a second: monitor status, devices, supply voltage)"
	i=0
	while [ $i -lt "$PLUG_WAIT" ]; do
		st=$(for f in "$MON"/status/*; do [ -f "$f" ] && printf '%s=%s ' "${f##*/}" "$(cat "$f" 2>/dev/null)"; done)
		dev=$(ls "$R/sys/bus/usb/devices" 2>/dev/null | tr '\n' ' ')
		v=$(cat "$R"/sys/class/power_supply/*/voltage_now 2>/dev/null | tr '\n' ' ')
		echo "t=$i $st| devs: $dev| mV/uV: $v"
		sleep 1; i=$((i + 1))
	done
	say "Listo. Puedes dejar el dispositivo conectado.\nTerminando el informe..." 2

	sec "8. after plugging in"
	snapshot
	sec "9. kernel log since the start of the test"
	dmesg 2>/dev/null | tail -n +"$((DMESG_BEFORE + 1))"
fi

sec "11. usbhostd: state, its log, the network it set up"
run cat "$R/tmp/usbhost.state"
echo "-- /tmp/usbhostd.log (last 150 lines):"
tail -n 150 "$R/tmp/usbhostd.log" 2>&1
echo "-- usbhostd, WiFi and DHCP processes (from /proc: busybox may have no ps):"
np=0
for p in "$R"/proc/[0-9]*; do
	[ -d "$p" ] || continue
	np=$((np + 1))
	# comm first: the kernel's own name for it, no tr or NUL handling needed
	c=$(cat "$p/comm" 2>/dev/null) # e.g. usbhostd.sh, udhcpc
	a=$(sed 's/\x0/ /g' "$p/cmdline" 2>/dev/null)
	case "$c $a" in *usbhostd*|*wpa_supplicant*|*udhcpc*) echo "${p##*/}: [$c] $a";; esac
done
echo "($np processes looked at)"
for f in "$R"/tmp/wifi.*; do [ -f "$f" ] && echo "${f##*/}: $(cat "$f")"; done
[ -f "$R/tmp/wifi-scan" ] && { echo "-- last scan:"; cat "$R/tmp/wifi-scan"; }
for c in wpa_cli /usr/sbin/wpa_cli; do
	command -v "$c" >/dev/null 2>&1 || continue
	for i in $(ls "$R/tmp/wpa_supplicant" 2>/dev/null); do echo "-- wpa_cli status $i:"; "$c" -p "$R/tmp/wpa_supplicant" -i "$i" status 2>&1; done
	break
done
echo "-- /userdata/Profile confs (passwords hidden):"
for f in ethernet.conf wifi.conf; do
	[ -f "$R/userdata/Profile/$f" ] && { echo "$f:"; sed 's/^\([[:space:]]*WIFI_PSK=\).*/\1(hidden)/' "$R/userdata/Profile/$f" | { cat -A 2>/dev/null || cat; } | head -20; }
done
ls "$R/userdata/Profile/modules" "$R/userdata/Profile/firmware" "$R/userdata/Profile/bin" 2>&1
run route -n
run cat "$R/tmp/resolv.conf"

sec "10. kernel log: USB lines since boot"
dmesg 2>/dev/null | grep -iE 'usb|otg|vbus|umonitor|xhci|dwc3|hid|input:|snd|midi|charger|wall' | tail -150

echo
echo "end"
exec >&3 2>&1
sync
say "Informe guardado en\n${OUT#$R}" 4
