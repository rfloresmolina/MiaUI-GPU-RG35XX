#!/bin/sh
# hdmid: HDMI output for the original RG35XX (ATM7039S).
#
# Polls the kernel switches once a second (udevd is not running on MiaUI, so
# the udev rules in /etc/udev/rules.d never fire) and:
#   - cable in:  mirrors the LCD to HDMI in the chosen resolution; cable out:
#                stops the mirror. The resolution goes through the HDMI
#                driver's "vid" file, which takes the driver's own mode number
#                (OWL_TV_MOD_*: 1 720p50, 2 720p60, 3 1080p50, 4 1080p60,
#                5 576p, 6 480p, 7 DVI), not a CEA code, and reads back the
#                CEA code. fb1/mode is no use: fb1 has no memory and no modes
#                on this kernel (patch 0021). On every plug the driver picks a
#                mode from the EDID by itself, a moment after the cable state
#                changes, so the mode is checked every second and set again.
#   - audio:     headphones (h2w) > HDMI > speaker. The codec already moves
#                between speaker and headphones on its own; we only choose
#                codec (hw:0,0) or HDMI (hw:0,1).
#                HDMI audio is S32_LE only, hence the plug in front of it.
#                /etc is read-only: the HDMI config is bind-mounted over
#                /etc/asound.conf, and unmounted to go back to the stock one.
#                A game picks the output when it opens audio, so a running
#                game keeps the old output until it is restarted.
#                KNOWN ISSUE: unplugging the cable while a game plays on HDMI
#                stops the HDMI audio clock; the game's audio buffer never
#                drains and minarch (paced by audio) crawls and can't quit.
#                Plugging back in doesn't resume that stream (a new one works).
#                Needs minarch to reopen audio when GetHDMI() changes.
#   - volume:    keymon's volume keys write /sys/class/volume/value (0-40),
#                which only drives the codec amplifier; while audio is on
#                HDMI that value is copied to the softvol "Master" control.
#
# Settings (optional) in $HDMI_CONF:
#   HDMI_RES=480p             480p, 576p, 720p, 720p50, 1080p, 1080p50, or
#                             auto (the driver's choice from the EDID)
#   HDMI_LCD_OFF=0            1 = turn the internal screen off while on HDMI
# The file $RES_FILE (one of the HDMI_RES values), when there, wins over
# HDMI_RES; it is read every second, so a change applies at once. The Quick
# Menu's "TV only on HDMI" switch is the file $TV_ONLY, also read every second.

HDMI_STATE=/sys/class/switch/hdmi/state
JACK_STATE=/sys/class/switch/h2w/state
MIRROR=/sys/class/graphics/fb0/mirror_to_hdmi
HDMI_VID=/sys/devices/b02c0000.hdmi/vid
FB0_PAN=/sys/class/graphics/fb0/pan
VOLUME=/sys/class/volume/value
BL_POWER=/sys/class/backlight/backlight.2/bl_power
ASOUND=/etc/asound.conf
ASOUND_HDMI=/tmp/asound-hdmi.conf
HDMI_CONF=${HDMI_CONF:-/userdata/Profile/hdmi.conf}
TV_ONLY=/userdata/Profile/hdmi-tv-only
RES_FILE=/userdata/Profile/hdmi-res
LOG=/tmp/hdmid.log

HDMI_RES=480p
HDMI_LCD_OFF=0
[ -f "$HDMI_CONF" ] && . "$HDMI_CONF"
# older configs: HDMI_MODE=D:720x480p-59 (an fb1/modes line)
[ -n "$HDMI_MODE" ] && case "$HDMI_MODE" in
	*720x480*) HDMI_RES=480p ;; *720x576*) HDMI_RES=576p ;;
	*1280x720p-50) HDMI_RES=720p50 ;; *1280x720*) HDMI_RES=720p ;;
	*1920x1080p-50) HDMI_RES=1080p50 ;; *1920x1080*) HDMI_RES=1080p ;;
esac

log() { echo "$(date +%T) $*" >> "$LOG"; }
get() { cat "$1" 2>/dev/null || echo 0; }
lcd_off() { [ "$HDMI_LCD_OFF" = 1 ] || [ -e "$TV_ONLY" ]; }

# wanted resolution -> "<driver mode> <CEA code>"; nothing for auto
res_ids() {
	case "$1" in
	480p) echo "6 2" ;; 576p) echo "5 17" ;;
	720p) echo "2 4" ;; 720p50) echo "1 19" ;;
	1080p) echo "4 16" ;; 1080p50) echo "3 31" ;;
	esac
}
want_res() { r=$(head -n1 "$RES_FILE" 2>/dev/null); echo "${r:-$HDMI_RES}"; }

# Sets the wanted mode when the output has another one. The driver's set_vid
# reprograms the HDMI output; the mirrored overlay keeps the old geometry
# until the mirror is started again, which rescales it to the new mode.
# A few tries per plug, so a sink that keeps refusing doesn't flicker forever.
res_check() {
	res=$(want_res)
	[ "$res" != "$last_res" ] && { last_res=$res; res_tries=0; }
	set -- $(res_ids "$res")
	[ -n "$1" ] || return 0
	[ "$(get "$HDMI_VID")" = "$2" ] && return 0
	[ "$res_tries" -ge 3 ] && return 0
	res_tries=$((res_tries + 1))
	echo "$1" > "$HDMI_VID"
	echo 0 > "$MIRROR"
	echo 1 > "$MIRROR"
	get "$FB0_PAN" > "$FB0_PAN"
	log "mode $res (cea $(get "$HDMI_VID"))"
}

write_asound_hdmi() {
	cat > "$ASOUND_HDMI" <<-EOF
	# written by hdmid: audio to HDMI (hw:0,1 takes S32_LE only)
	pcm.!default {
	    type plug
	    slave.pcm "softvol"
	}
	pcm.softvol {
	    type softvol
	    slave { pcm "hw:0,1" }
	    control { name "Master" card 0 }
	    min_dB -51.0
	    max_dB 0.0
	    resolution 100
	}
	ctl.!default {
	    type hw
	    card 0
	}
	EOF
}

asound_is_hdmi() { grep -q 'hw:0,1' "$ASOUND" 2>/dev/null; }

# The softvol "Master" control only exists once something plays through it,
# and on this kernel (3.10) a user control belongs to the process that made
# it for as long as that one keeps the card open: if a game makes it, amixer
# gets "Operation not permitted" and the volume keys do nothing on the TV
# until the game is closed. So make it here first, with a moment of silence.
master_ready() {
	amixer cget name=Master >/dev/null 2>&1 && return
	head -c 19200 /dev/zero | aplay -q -t raw -f S16_LE -c 2 -r 48000 - >/dev/null 2>&1
	if amixer cget name=Master >/dev/null 2>&1; then log "Master control made"
	else log "Master control missing"; fi
}

audio_to_hdmi() {
	write_asound_hdmi
	asound_is_hdmi || mount --bind "$ASOUND_HDMI" "$ASOUND"
	master_ready
	last_vol=-1 # force a Master update
	log "audio -> hdmi"
}

audio_to_codec() {
	while asound_is_hdmi; do umount "$ASOUND" 2>/dev/null || break; done
	amixer -q sset Master 100% # the stock config also goes through Master
	log "audio -> codec"
}

video_on() {
	echo 1 > "$MIRROR"
	res_tries=0
	lcd_off && { echo 4 > "$BL_POWER"; lcd_forced=1; }
	log "video -> hdmi (cea $(get "$HDMI_VID"))"
}

video_off() {
	echo 0 > "$MIRROR"
	echo 0 > "$BL_POWER"
	lcd_forced=0
	log "video -> lcd"
}

stop() {
	[ "$(get "$MIRROR")" = 1 ] && video_off
	asound_is_hdmi && audio_to_codec
	exit 0
}
trap stop INT TERM

log "start (res $(want_res), lcd_off $HDMI_LCD_OFF, tv_only $([ -e "$TV_ONLY" ] && echo 1 || echo 0))"
refresh=0
hdmi=-1
out=none
last_vol=-1
lcd_forced=0
res_tries=0
last_res=
while :; do
	h=$(get "$HDMI_STATE")
	if [ "$h" != "$hdmi" ]; then
		hdmi=$h
		if [ "$hdmi" = 1 ]; then video_on; refresh=8; else video_off; refresh=0; fi
	elif [ "$refresh" -gt 0 ]; then
		# On a hot plug the HDMI driver reprograms the output by itself a few
		# seconds after we set the mode (dmesg: "best_vid ... 1280 yres 720"),
		# and the mirrored overlay keeps the old geometry: garbage on the TV
		# until the next frame flip, which in an idle menu may never come.
		# Writing the current pan back goes through owlfb_apply_changes and
		# recopies the overlay, without moving the picture.
		get "$FB0_PAN" > "$FB0_PAN"
		refresh=$((refresh - 1))
	fi
	[ "$hdmi" = 1 ] && res_check
	# TV only: MiaUI turns the screen back on when it wakes from sleep, so
	# off again; and the switch may change while on HDMI (the screen comes
	# back only if it was turned off here)
	if [ "$hdmi" = 1 ] && lcd_off; then
		[ "$(get "$BL_POWER")" != 4 ] && { echo 4 > "$BL_POWER"; [ "$lcd_forced" = 1 ] || log "lcd off (tv only)"; }
		lcd_forced=1
	elif [ "$lcd_forced" = 1 ]; then
		echo 0 > "$BL_POWER"
		lcd_forced=0
		log "lcd on (tv only off)"
	fi

	if [ "$hdmi" = 1 ] && [ "$(get "$JACK_STATE")" = 0 ]; then want=hdmi; else want=codec; fi
	if [ "$want" != "$out" ]; then
		out=$want
		if [ "$out" = hdmi ]; then audio_to_hdmi; else audio_to_codec; fi
	fi

	if [ "$out" = hdmi ]; then
		v=$(get "$VOLUME")
		if [ "$v" != "$last_vol" ]; then
			# tried again every second until it takes (see master_ready)
			if amixer -q sset Master "$((v * 100 / 40))%" 2>/dev/null; then last_vol=$v
			elif [ "$vol_err" != "$v" ]; then vol_err=$v; log "volume $v: Master not writable"; fi
		fi
	fi
	sleep 1
done
