#!/usr/bin/env python3
"""Builds an Updater.pak folder in MiaUI's own update format (miaui-update-plan/1),
the one the official releases use, from a list of files.

    make_update.py OUT_PAK VERSION FROM SPEC.json

SPEC.json:
    {"files":  [{"src": "local/path", "p": "/usr/sbin/x", "m": 493, "u": 0, "g": 0}],
     "dirs":   [{"p": "/userdata/Tools/X.pak", "m": 511, "u": 1000, "g": 100}],
     "delete": ["/usr/sbin/old"],          # files to remove
     "rmdir":  ["/userdata/Tools/X.pak"]}  # folders to remove if empty, deepest first

OUT_PAK gets launch.sh and local_updater.py (copied from release/updater/) and
update_<crc32>.tar.gz, whose first member is plan.json.
"""
import hashlib, io, json, os, shutil, sys, tarfile, time, zlib

HERE = os.path.dirname(os.path.abspath(__file__))


def main(out, version, frm, spec_path):
    spec = json.load(open(spec_path))
    files = []
    for f in spec.get("files", []):
        data = open(f["src"], "rb").read()
        area = "userdata" if f["p"].startswith("/userdata/") else "rootfs"
        files.append(({"p": f["p"], "n": area + f["p"], "s": len(data),
                       "h": hashlib.md5(data).hexdigest(), "m": f["m"], "u": f["u"], "g": f["g"]}, data))
    plan = {"schema": "miaui-update-plan/1", "version": version, "from": [frm],
            "created": time.strftime("%Y-%m-%d %H:%M:%S"), "image": "",
            "boot": False, "rootfs": any(e["n"].startswith("rootfs/") for e, _ in files),
            "bytes": sum(e["s"] for e, _ in files), "files": [e for e, _ in files],
            "dirs": spec.get("dirs", []), "links": [], "meta": [],
            "delete": spec.get("delete", []), "rmdir": spec.get("rmdir", [])}
    if spec.get("delete") or spec.get("rmdir"):
        plan["rootfs"] = plan["rootfs"] or any(not p.startswith("/userdata/") for p in plan["delete"])

    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz", format=tarfile.GNU_FORMAT) as tar:
        def add(name, data, mode=0o644):
            ti = tarfile.TarInfo(name); ti.size = len(data); ti.mode = mode; ti.mtime = int(time.time())
            tar.addfile(ti, io.BytesIO(data))
        add("plan.json", json.dumps(plan, indent=1).encode())
        for e, data in files:
            add(e["n"], data, e["m"])
    blob = buf.getvalue()
    if os.path.exists(out):
        shutil.rmtree(out)
    os.makedirs(out)
    for n in ("launch.sh", "local_updater.py"):
        shutil.copy(os.path.join(HERE, "updater", n), out)
    os.chmod(os.path.join(out, "launch.sh"), 0o755)
    name = "update_%08x.tar.gz" % (zlib.crc32(blob) & 0xFFFFFFFF)
    open(os.path.join(out, name), "wb").write(blob)
    print(out, name, len(blob), "bytes,", len(files), "files")


if __name__ == "__main__":
    main(*sys.argv[1:])
