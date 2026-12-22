# SPDX-License-Identifier: GPL-2.0
"""FAT16 without mtools or dosfstools: a writer for a fresh filesystem, and
a separate reader to check it.

The USL-5P's boot partition is FAT16 because its SPL reads u-boot.img out of
it, and building one used to need mkfs.vfat and mcopy. Both are host
packages, which are not always installable where a card is built. A FAT16
with a handful of files in it is a boot sector, two copies of the FAT, a
root directory and contiguous files, so it is written here directly.

It is also deterministic: the volume serial and every timestamp are fixed
(SOURCE_DATE_EPOCH if set), so the same files make the same bytes.

The reader shares no code with the writer, on purpose: a writer that
misplaces a cluster and a reader that misplaces it the same way would agree.
It follows the on-disk structures from the boot sector out, as U-Boot does.

    write_fat16(img, sectors, root, label, hidden=0)
    read_fat(img) -> {"path/name": bytes}
"""
import os
import struct
import time

SECTOR = 512
ROOT_ENTRIES = 512          # 32 sectors, what mkfs.fat uses for a hard disk
ATTR_DIR, ATTR_ARCHIVE, ATTR_VOLUME, ATTR_LFN = 0x10, 0x20, 0x08, 0x0f
SHORT_OK = set(b"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'()-@^_`{}~")


# -------------------------------------------------------------------- writer
def _geometry(sectors):
    """Sectors per cluster and per FAT for a FAT16 of this size."""
    for spc in (1, 2, 4, 8, 16, 32, 64):
        root = ROOT_ENTRIES * 32 // SECTOR
        # Solve for the FAT size: it has to cover the clusters it leaves room for.
        fat = 1
        while True:
            data = sectors - 1 - 2 * fat - root
            clusters = data // spc
            need = -(-(clusters + 2) * 2 // SECTOR)
            if need <= fat:
                break
            fat = need
        if 4085 <= clusters <= 65524 and spc * SECTOR <= 32768:
            # The smallest cluster that is still FAT16 wastes least; but
            # stay at or above 2 KiB, as mkfs.fat does for a disk this size.
            if spc * SECTOR >= 2048 or clusters > 65524 // 2:
                return spc, fat, clusters
    raise ValueError(f"{sectors} sectors cannot be a FAT16")


def _stamp():
    t = int(os.environ.get("SOURCE_DATE_EPOCH", 1767225600))   # 2026-01-01
    tm = time.gmtime(t)
    date = ((max(tm.tm_year, 1980) - 1980) << 9) | (tm.tm_mon << 5) | tm.tm_mday
    clock = (tm.tm_hour << 11) | (tm.tm_min << 5) | (tm.tm_sec // 2)
    return date, clock


def _short_name(name, taken):
    """An 8.3 name, and whether the long name is needed beside it.

    A name that is 8.3 in one case is stored as a short entry alone, with the
    NT case bits saying which half is lower case; anything else gets a long
    name and a NAME~n short one, as Windows and Linux do."""
    base, dot, ext = name.rpartition(".")
    if not dot:
        base, ext = name, ""
    b, e = base.upper().encode("latin-1", "replace"), ext.upper().encode("latin-1", "replace")
    fits = (1 <= len(b) <= 8 and len(e) <= 3 and name.count(".") <= 1
            and all(c in SHORT_OK for c in b + e))
    if fits:
        case = 0
        for part, upper, bit in ((base, b, 0x08), (ext, e, 0x10)):
            if part and part == part.lower() and part != part.upper():
                case |= bit
            elif part != upper.decode("latin-1"):
                fits = False            # mixed case: needs a long name
        if fits:
            short = b.ljust(8) + e.ljust(3)
            if short not in taken:
                return short, case, False
    stem = bytes(c for c in b if c in SHORT_OK)[:6] or b"_"
    tail = bytes(c for c in e if c in SHORT_OK)[:3]
    for n in range(1, 1000):
        mark = b"~%d" % n
        short = (stem[:8 - len(mark)] + mark).ljust(8) + tail.ljust(3)
        if short not in taken:
            return short, 0, True
    raise ValueError(f"no short name left for {name}")


def _lfn_entries(name, short):
    csum = 0
    for c in short:
        csum = (((csum & 1) << 7) + (csum >> 1) + c) & 0xff
    units = name.encode("utf-16-le")
    units = [units[i:i + 2] for i in range(0, len(units), 2)]
    if len(units) % 13:
        units += [b"\0\0"] + [b"\xff\xff"] * (12 - len(units) % 13)
    chunks = [units[i:i + 13] for i in range(0, len(units), 13)]
    out = []
    for seq, chunk in enumerate(chunks, 1):
        order = seq | (0x40 if seq == len(chunks) else 0)
        c = b"".join(chunk)
        out.append(bytes([order]) + c[0:10] + bytes([ATTR_LFN, 0, csum])
                   + c[10:22] + b"\0\0" + c[22:26])
    return list(reversed(out))


def _entry(short, attr, case, cluster, size, date, clock):
    return struct.pack("<11sBBBHHHHHHHI", short, attr, case, 0, clock, date,
                       date, 0, clock, date, cluster, size)


def write_fat16(img, sectors, root, label="", hidden=0):
    """A fresh FAT16 of `sectors` sectors holding the tree at `root`."""
    spc, fat_sectors, clusters = _geometry(sectors)
    root_sectors = ROOT_ENTRIES * 32 // SECTOR
    data_start = 1 + 2 * fat_sectors + root_sectors
    csize = spc * SECTOR
    date, clock = _stamp()

    fat = [0xfff8, 0xffff] + [0] * clusters
    data = {}                    # cluster -> bytes
    next_free = [2]

    def alloc(nbytes):
        n = max(1, -(-nbytes // csize))
        first = next_free[0]
        if first + n - 2 > clusters:
            raise ValueError("the files do not fit the partition")
        for c in range(first, first + n):
            fat[c] = c + 1 if c < first + n - 1 else 0xffff
        next_free[0] += n
        return first

    def put(first, blob):
        for i in range(0, max(len(blob), 1), csize):
            data[first + i // csize] = blob[i:i + csize].ljust(csize, b"\0")

    def directory(path, own, parent):
        """The entries of the directory at path; subdirectories recursively."""
        entries = []
        if own:     # not the root: . and .. first
            entries.append(_entry(b".          ", ATTR_DIR, 0, own, 0, date, clock))
            entries.append(_entry(b"..         ", ATTR_DIR, 0, parent, 0, date, clock))
        taken = set()
        names = sorted(os.listdir(path))
        for name in names:
            full = os.path.join(path, name)
            short, case, needs_lfn = _short_name(name, taken)
            taken.add(short)
            if os.path.isdir(full):
                # Size the subdirectory first, then allocate and fill it.
                count = 2 + sum(1 + (-(-len(n) // 13) + 1)
                                for n in os.listdir(full))
                first = alloc(count * 32)
                blob = directory(full, first, own)
                put(first, blob)
                attr, size = ATTR_DIR, 0
            else:
                blob = open(full, "rb").read()
                first = alloc(len(blob)) if blob else 0
                if blob:
                    put(first, blob)
                attr, size = ATTR_ARCHIVE, len(blob)
            if needs_lfn:
                entries.extend(_lfn_entries(name, short))
            entries.append(_entry(short, attr, case, first, size, date, clock))
        return b"".join(entries)

    vol = label.upper().encode("latin-1", "replace")[:11].ljust(11) if label else b"NO NAME    "
    root_blob = b""
    if label:
        root_blob += _entry(vol, ATTR_VOLUME, 0, 0, 0, date, clock)
    root_blob += directory(root, 0, 0)
    if len(root_blob) > ROOT_ENTRIES * 32:
        raise ValueError("too many entries for the root directory")

    serial = 0x4c414e44                     # "LAND": fixed, so builds repeat
    boot = struct.pack("<3s8sHBHBHHBHHHII", b"\xeb\x3c\x90", b"lndskfun",
                       SECTOR, spc, 1, 2, ROOT_ENTRIES,
                       sectors if sectors < 0x10000 else 0, 0xf8, fat_sectors,
                       63, 255, hidden, sectors if sectors >= 0x10000 else 0)
    boot += struct.pack("<BBBI11s8s", 0x80, 0, 0x29, serial, vol, b"FAT16   ")
    boot = boot.ljust(510, b"\0") + b"\x55\xaa"

    fat_blob = b"".join(struct.pack("<H", v) for v in fat)
    fat_blob = fat_blob.ljust(fat_sectors * SECTOR, b"\0")

    with open(img, "wb") as f:
        f.truncate(sectors * SECTOR)
        f.write(boot)
        f.write(fat_blob)
        f.write(fat_blob)
        f.write(root_blob)
        for c in sorted(data):
            f.seek((data_start + (c - 2) * spc) * SECTOR)
            f.write(data[c])


# -------------------------------------------------------------------- reader
def read_fat(img):
    """Every file in a FAT12/16 image, as {path: bytes}. For checking."""
    raw = open(img, "rb").read()
    bps, spc, rsvd, nfats, nroot, tot16, _media, fatsz = struct.unpack_from(
        "<HBHBHHBH", raw, 11)
    if raw[510:512] != b"\x55\xaa" or bps != SECTOR:
        raise ValueError("not a FAT boot sector")
    if fatsz == 0 or nroot == 0:
        # A checker that cannot read something must not report it empty.
        raise ValueError("a FAT32, which this reader does not read")
    tot = tot16 or struct.unpack_from("<I", raw, 32)[0]
    fat_off = rsvd * bps
    root_off = fat_off + nfats * fatsz * bps
    data_off = root_off + nroot * 32
    nclusters = (tot * bps - data_off) // (spc * bps)
    if not 4085 <= nclusters <= 65524:
        raise ValueError(f"{nclusters} clusters is not a FAT16")
    if raw[fat_off:fat_off + fatsz * bps] != raw[fat_off + fatsz * bps:root_off]:
        raise ValueError("the two FATs differ")

    def chain(first):
        c, seen = first, []
        while 2 <= c < 0xfff8:
            if c in seen or c - 2 >= nclusters:
                raise ValueError(f"bad cluster chain from {first}")
            seen.append(c)
            c = struct.unpack_from("<H", raw, fat_off + 2 * c)[0]
        return seen

    def clusters_bytes(first):
        size = spc * bps
        return b"".join(raw[data_off + (c - 2) * size:data_off + (c - 1) * size]
                        for c in chain(first))

    files = {}

    def walk(blob, prefix):
        lfn = []
        for i in range(0, len(blob), 32):
            e = blob[i:i + 32]
            if e[0] == 0:
                break
            if e[0] == 0xe5:
                lfn = []
                continue
            attr = e[11]
            if attr == ATTR_LFN:
                part = e[1:11] + e[14:26] + e[28:32]
                lfn.insert(0, part)
                continue
            if attr & ATTR_VOLUME:
                lfn = []
                continue
            name = e[0:8].rstrip(b" ").decode("latin-1")
            ext = e[8:11].rstrip(b" ").decode("latin-1")
            if e[12] & 0x08:
                name = name.lower()
            if e[12] & 0x10:
                ext = ext.lower()
            short = name + ("." + ext if ext else "")
            if lfn:
                long_ = b"".join(lfn).decode("utf-16-le").split("\0")[0]
                lfn = []
            else:
                long_ = short
            if short in (".", ".."):
                continue
            first = struct.unpack_from("<H", e, 26)[0]
            size = struct.unpack_from("<I", e, 28)[0]
            path = prefix + long_
            if attr & ATTR_DIR:
                walk(clusters_bytes(first), path + "/")
            else:
                content = clusters_bytes(first)[:size] if size else b""
                if len(content) != size:
                    raise ValueError(f"{path}: chain shorter than its size")
                files[path] = content

    walk(raw[root_off:data_off], "")
    return files
