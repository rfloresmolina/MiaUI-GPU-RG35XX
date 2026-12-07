#!/usr/bin/env python3
"""Wraps a zImage in a U-Boot legacy header, with the same fields as the RG35XX's p1:/uImage (mkimage -A arm -O linux
-T kernel -C none -a 0x8000 -e 0x8000 -n Linux-3.10.37), without needing u-boot-tools.

    mkuimage.py ZIMAGE OUT_UIMAGE [--name NAME]
"""
import struct
import sys
import time
import zlib

IH_MAGIC: int = 0x27051956
IH_OS_LINUX, IH_ARCH_ARM, IH_TYPE_KERNEL, IH_COMP_NONE = 5, 2, 2, 0
LOAD_ADDR: int = 0x8000


def make_uimage(data: bytes, name: str) -> bytes:
    """Returns the 64-byte legacy header followed by `data`.

    Args:
        data: The zImage.
        name: Image name (up to 32 bytes).
    """
    def header(hcrc: int) -> bytes:
        return struct.pack(">7I4B32s", IH_MAGIC, hcrc, int(time.time()), len(data), LOAD_ADDR, LOAD_ADDR,
                           zlib.crc32(data) & 0xFFFFFFFF, IH_OS_LINUX, IH_ARCH_ARM, IH_TYPE_KERNEL, IH_COMP_NONE,
                           name.encode()[:32])
    h = header(0)
    return header(zlib.crc32(h) & 0xFFFFFFFF) + data


def main() -> None:
    """Command line entry."""
    args = sys.argv[1:]
    name = "Linux-3.10.37"
    if "--name" in args:
        k = args.index("--name")
        name = args[k + 1]
        del args[k:k + 2]
    open(args[1], "wb").write(make_uimage(open(args[0], "rb").read(), name))


if __name__ == "__main__":
    main()
