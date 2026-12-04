#!/bin/sh
# Builds build/hdmi/{HDMI Update.pak,HDMI Restore.pak} from the compiled
# minarch and libmsettings and the hdmid scripts. Run after building both.
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
OUT="$ROOT/build/hdmi"
UP="$OUT/HDMI Update.pak"
RE="$OUT/HDMI Restore.pak"
rm -rf "$OUT"; mkdir -p "$UP/payload" "$RE"

cp "$ROOT/src/minarch/build/rg35xx/minarch.elf"  "$UP/payload/"
cp "$ROOT/src/libmsettings/libmsettings.so"      "$UP/payload/"
cp "$ROOT/skeleton/SYSTEM/usr/bin/hdmid.sh"       "$UP/payload/"
cp "$ROOT/skeleton/SYSTEM/etc/init.d/S08hdmi"     "$UP/payload/"
# the build keeps debug info: not needed on the console
STRIP=${CROSS_COMPILE:-arm-buildroot-linux-gnueabihf-}strip
command -v "$STRIP" >/dev/null && "$STRIP" "$UP/payload/minarch.elf"
cp "$(dirname "$0")/install.sh" "$UP/launch.sh"
cp "$(dirname "$0")/restore.sh" "$RE/launch.sh"
chmod 755 "$UP/launch.sh" "$RE/launch.sh" "$UP/payload/"*

echo "hdmi $(git -C "$ROOT" rev-parse --short HEAD) $(date +%Y-%m-%d)" > "$UP/payload/VERSION"
(cd "$UP/payload" && md5sum minarch.elf libmsettings.so hdmid.sh S08hdmi > MD5SUMS)

# CRLF would break the scripts on the console
for f in "$UP/launch.sh" "$RE/launch.sh" "$UP/payload/hdmid.sh" "$UP/payload/S08hdmi"; do
	if grep -q "$(printf '\r')" "$f"; then echo "CRLF en $f" >&2; exit 1; fi
done
# zip with the unix permissions kept (no zip(1) in this WSL)
python3 - "$OUT" <<'PY'
import os, sys, zipfile
out = sys.argv[1]
with zipfile.ZipFile(os.path.join(out, "hdmi-update.zip"), "w", zipfile.ZIP_DEFLATED) as z:
    for pak in ("HDMI Update.pak", "HDMI Restore.pak"):
        for dirpath, _, files in os.walk(os.path.join(out, pak)):
            for f in sorted(files):
                full = os.path.join(dirpath, f)
                info = zipfile.ZipInfo(os.path.relpath(full, out))
                info.external_attr = (os.stat(full).st_mode & 0xFFFF) << 16
                info.compress_type = zipfile.ZIP_DEFLATED
                with open(full, "rb") as fh: z.writestr(info, fh.read())
PY
ls -l "$OUT" "$UP/payload"
cat "$UP/payload/VERSION"
