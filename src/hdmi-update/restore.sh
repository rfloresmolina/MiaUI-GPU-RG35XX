#!/bin/sh
# HDMI Restore.pak: undoes "HDMI Update.pak" with the backup it made.

MSG=/opt/minui/bin/msg.elf
BACKUP=/userdata/Profile/hdmi-backup

FILES="
minarch.elf:/opt/minui/bin/minarch.elf
libmsettings.so:/lib/libmsettings.so
hdmid.sh:/usr/bin/hdmid.sh
S08hdmi:/etc/init.d/S08hdmi
"

say()  { "$MSG" --info  "title=HDMI" "text=$1" "delay=${2:-3}" >/dev/null 2>&1; }
fail() { sync; mount -o remount,ro / 2>/dev/null; "$MSG" --error "title=HDMI" "text=$1" "delay=6" >/dev/null 2>&1; exit 1; }

[ -d "$BACKUP" ] || fail "No hay respaldo:\nel soporte HDMI no está instalado"

/etc/init.d/S08hdmi stop >/dev/null 2>&1
sleep 1
mount -o remount,rw / || fail "No se pudo montar\nel sistema en escritura"
for entry in $FILES; do
	name=${entry%%:*}; dest=${entry#*:}
	grep -q " $dest " /proc/mounts && umount -l "$dest"
	if [ -e "$BACKUP/$name" ]; then
		cp -p "$BACKUP/$name" "$dest.new" && mv -f "$dest.new" "$dest" || fail "No se pudo restaurar\n$dest"
	elif grep -qx "$dest" "$BACKUP/new.txt" 2>/dev/null; then
		rm -f "$dest"
	fi
done
sync
mount -o remount,ro / || true
rm -rf "$BACKUP"
say "Sistema original restaurado.\nReinicia la consola." 4
