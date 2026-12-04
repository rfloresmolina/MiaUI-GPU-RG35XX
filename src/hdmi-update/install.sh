#!/bin/sh
# HDMI Update.pak: installs the fork's HDMI support on the read-only system.
# The originals are kept in $BACKUP on the first install; "HDMI Restore.pak"
# puts them back. Same remount dance as SD Tool: rw only while copying.

PAK=$(dirname "$0")
MSG=/opt/minui/bin/msg.elf
BACKUP=/userdata/Profile/hdmi-backup

# payload file : destination
FILES="
minarch.elf:/opt/minui/bin/minarch.elf
libmsettings.so:/lib/libmsettings.so
hdmid.sh:/usr/bin/hdmid.sh
S08hdmi:/etc/init.d/S08hdmi
"

say()  { "$MSG" --info  "title=HDMI" "text=$1" "delay=${2:-3}" >/dev/null 2>&1; }
fail() { sync; mount -o remount,ro / 2>/dev/null; "$MSG" --error "title=HDMI" "text=$1" "delay=6" >/dev/null 2>&1; exit 1; }

cd "$PAK/payload" || fail "Falta la carpeta payload"
md5sum -c MD5SUMS >/dev/null 2>&1 || fail "Archivos del paquete dañados.\nVuelve a copiar el pak."

mount -o remount,rw / || fail "No se pudo montar\nel sistema en escritura"

mkdir -p "$BACKUP"
for entry in $FILES; do
	name=${entry%%:*}; dest=${entry#*:}
	# a test bind mount (adb) over the destination would swallow the copy
	grep -q " $dest " /proc/mounts && umount -l "$dest"
	# back up the original once: later updates must not overwrite it
	if [ ! -e "$BACKUP/$name" ] && ! grep -qx "$dest" "$BACKUP/new.txt" 2>/dev/null; then
		if [ -e "$dest" ]; then cp -p "$dest" "$BACKUP/$name" || fail "No se pudo respaldar\n$dest"
		else echo "$dest" >> "$BACKUP/new.txt"; fi
	fi
	# copy beside it, then rename: whoever has the old one open keeps it
	cp "$name" "$dest.new" && chmod 755 "$dest.new" && mv -f "$dest.new" "$dest" || fail "No se pudo copiar\n$dest"
done
cp VERSION "$BACKUP/installed.txt"
sync
mount -o remount,ro / || true

/etc/init.d/S08hdmi restart >/dev/null 2>&1
say "Soporte HDMI instalado\n$(cat VERSION)" 3
