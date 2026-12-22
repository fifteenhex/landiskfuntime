#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Compare two builds of the same box: `make repro-check`'s verdict.

    reprocmp.py <first build's box dir> <second build's box dir> <board>

Identical images: exit 0. Otherwise it says where they differ in terms of
the card - the SPL in the sectors before the first partition, or partition
N - and, for the root, which files (each root's /etc/version lists the
sha256 of every file in it), then exits 1.
"""
import os
import struct
import sys

SECTOR = 512


def regions(img):
    """(name, first byte, end byte) for the SPL area and each partition."""
    with open(img, "rb") as f:
        mbr = f.read(SECTOR)
    out = []
    first = None
    for i in range(4):
        e = mbr[0x1be + 16 * i:0x1be + 16 * i + 16]
        start, count = struct.unpack("<II", e[8:16])
        if count:
            out.append((f"partition {i + 1}", start * SECTOR,
                        (start + count) * SECTOR))
            first = start if first is None else min(first, start)
    out.insert(0, ("sector 0 and the SPL", 0, (first or 1) * SECTOR))
    return out


def version_sums(path):
    sums = {}
    try:
        for line in open(path):
            parts = line.split()
            if len(parts) == 2 and len(parts[0]) == 64:
                sums[parts[1]] = parts[0]
    except FileNotFoundError:
        pass
    return sums


def main():
    a, b, board = sys.argv[1:4]
    ia, ib = os.path.join(a, f"{board}.img"), os.path.join(b, f"{board}.img")
    da, db = open(ia, "rb").read(), open(ib, "rb").read()
    if da == db:
        print(f"  repro:   REPRODUCIBLE: the two {board}.img are identical, "
              f"{len(da)} bytes")
        return 0
    print(f"  repro:   DIFFERENT: {ia} and {ib}")
    if len(da) != len(db):
        print(f"           sizes {len(da)} and {len(db)}")
    for name, lo, hi in regions(ia):
        if da[lo:hi] != db[lo:hi]:
            n = sum(1 for x, y in zip(da[lo:hi], db[lo:hi]) if x != y)
            print(f"           {name}: {n} bytes differ")
    for name in ("rootfs.erofs", f"u-boot-{board}.env"):
        pa, pb = os.path.join(a, name), os.path.join(b, name)
        if os.path.exists(pa) and open(pa, "rb").read() != open(pb, "rb").read():
            print(f"           {name} differs")
    va = version_sums(os.path.join(a, "rootstage/etc/version"))
    vb = version_sums(os.path.join(b, "rootstage/etc/version"))
    for f in sorted(set(va) | set(vb)):
        if va.get(f) != vb.get(f):
            print(f"           root file {f} differs")
    return 1


if __name__ == "__main__":
    sys.exit(main())
