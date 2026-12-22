#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Build a bootable LANDISK disk image.

The start of it is not ours to choose. SH-IPL+g, the ROM monitor in the
board's flash, reads LBA 0 of the disk it booted from into RAM and jumps
there. So sector 0 is both code and partition table - the SPL's own boot stub
with our table merged into its last 66 bytes - and the rest of the SPL follows
in the sectors the stub reads. Only then does anything resembling a normal
disk start.

    LBA 0           sector 0 of u-boot-spl.bin, our partition table in it
    LBA 1..127      the rest of u-boot-spl.bin (the stub reads 127 sectors)
    LBA 128..2047   unused; no partition may start below 128
    LBA 2048..      the partitions named by --part

The first filesystem partition holds u-boot.img, which the SPL finds there by
name: it has either FAT or ext4 linked into it, and the DOS partition table,
so nothing past sector 0 is at a fixed offset. See README.md.

Three details are not obvious and each will cost an afternoon if missed:

  * An ext4 boot partition must leave metadata_csum off, or U-Boot's own ext4
    writer cannot update the files in it and `ext4write` fails with
    "** Error ext4fs_write() **" - which is how a kernel is replaced on a
    board whose only other input is a serial console.

  * sfdisk and friends write a fresh MBR bootstrap, which here is the SPL's
    boot code. That is why this builds sector 0 itself, and checks afterwards
    that the bytes below the partition table still match the SPL.

  * mke2fs -d and mcopy record the ownership of the staging tree, so a card
    built by an ordinary user carries that user's numeric uid. ext4 gets it
    set back to root; FAT has no ownership to get wrong.
"""
import argparse
import hashlib
import os
import shutil
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fat  # noqa: E402

SECTOR = 512
MIB = 1 << 20
PART_TABLE = 0x1be          # the four 16-byte entries in sector 0
ALIGN = 2048                # partitions start on a 1 MiB boundary

# MBR partition type per filesystem. A raw erofs is a Linux filesystem as far
# as the table is concerned; the FAT ones are the LBA variants, since nothing
# here is going to be read through the BIOS.
PART_TYPE = {"ext4": 0x83, "raw": 0x83, "fat16": 0x0e, "fat32": 0x0c}

# mtools refuses to touch anything that does not look like a floppy otherwise
MTOOLS_ENV = dict(os.environ, MTOOLS_SKIP_CHECK="1")


def tool(name):
    """mke2fs and friends are in /sbin, which is not always on PATH."""
    return shutil.which(name) or shutil.which(name, path="/sbin:/usr/sbin") or name


def run(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if r.returncode:
        sys.exit(f"{cmd[0]} failed:\n{r.stdout}{r.stderr}")
    return r.stdout


def chs(lba):
    """A CHS triple for tools that still look at one; LBA is what is used."""
    return bytes((0xfe, 0xff, 0xff))


def part_entry(bootable, ptype, start, count):
    return struct.pack("<B3sB3sII", 0x80 if bootable else 0, chs(start), ptype,
                       chs(start + count - 1), start, count)


def parse_size(text, fill_to):
    """<N>M, <N>s, or fill - the rest of the card."""
    if text == "fill":
        if not fill_to:
            sys.exit("a 'fill' partition needs --card-sectors")
        return None             # resolved once the start is known
    if text.endswith("M"):
        return int(float(text[:-1]) * MIB) // SECTOR
    if text.endswith("s"):
        return int(text[:-1])
    sys.exit(f"{text}: size is <N>M, <N>s or 'fill'")


class Part:
    def __init__(self, spec, fill_to):
        bits = spec.split(",")
        if len(bits) < 2:
            sys.exit(f"--part {spec}: expected <type>,<size>[,<source>]")
        self.fs, size = bits[0], bits[1]
        self.source = bits[2] if len(bits) > 2 else None
        if self.fs not in PART_TYPE:
            sys.exit(f"--part {spec}: type is one of {', '.join(PART_TYPE)}")
        if self.fs == "raw" and not self.source:
            sys.exit(f"--part {spec}: a raw partition needs a source image")
        self.sectors = parse_size(size, fill_to)
        self.start = None

    @property
    def is_fs(self):
        return self.fs in ("ext4", "fat16", "fat32")

    def __str__(self):
        return (f"{self.fs} at LBA {self.start}, {self.sectors} sectors "
                f"({self.sectors * SECTOR / MIB:.1f} MiB)"
                + (f", from {os.path.basename(self.source)}" if self.source else ""))


def stage(files, root):
    """Copy <path on the card>=<file here> pairs into a staging directory."""
    for dest, src in files:
        out = os.path.join(root, dest)
        os.makedirs(os.path.dirname(out) or root, exist_ok=True)
        shutil.copyfile(src, out)
        print(f"  card:    /{dest} from {src} ({os.path.getsize(src)} bytes)")


def mkext4(img, sectors, root, label):
    """An ext4 U-Boot can both read and write. See the note at the top."""
    run([tool("mke2fs"), "-q", "-F", "-t", "ext4",
         "-O", "^64bit,^metadata_csum", "-E", "root_owner=0:0",
         "-L", label, "-d", root, img, f"{sectors // 2}k"])
    # mke2fs -d copied the staging tree's ownership; nothing here needs a
    # privileged build to put it back.
    paths = []
    for dirpath, dirnames, filenames in os.walk(root):
        rel = os.path.relpath(dirpath, root)
        for name in sorted(dirnames) + sorted(filenames):
            paths.append("/" + os.path.normpath(os.path.join(rel, name)))
    script = "".join(f"sif {p} uid 0\nsif {p} gid 0\n" for p in paths)
    run([tool("debugfs"), "-w", "-f", "-", img], input=script)


def mkfat(img, sectors, root, label, bits, hidden=0):
    """FAT16 is written by tools/fat.py, which needs no host packages;
    FAT32, which no board here uses, still goes through mtools."""
    if bits == "16":
        fat.write_fat16(img, sectors, root, label, hidden)
        return
    with open(img, "wb") as f:
        f.truncate(sectors * SECTOR)
    run([tool("mkfs.vfat"), "-F", bits, "-n", label[:11], img])
    for dirpath, dirnames, filenames in os.walk(root):
        rel = os.path.relpath(dirpath, root)
        for name in sorted(dirnames):
            d = os.path.normpath(os.path.join(rel, name))
            run([tool("mmd"), "-i", img, f"::{d}"], env=MTOOLS_ENV)
        for name in sorted(filenames):
            f = os.path.normpath(os.path.join(rel, name))
            run([tool("mcopy"), "-i", img, os.path.join(dirpath, name),
                 f"::{f}"], env=MTOOLS_ENV)


def mkraw(img, sectors, source):
    size = os.path.getsize(source)
    if size > sectors * SECTOR:
        sys.exit(f"{source} is {size} bytes, which does not fit a "
                 f"{sectors * SECTOR} byte partition")
    with open(img, "wb") as o, open(source, "rb") as f:
        shutil.copyfileobj(f, o)
        o.truncate(sectors * SECTOR)
    print(f"  card:    {os.path.basename(source)} written raw "
          f"({size} bytes of {sectors * SECTOR})")


def extract(img, at, size, out):
    """Pull one partition out of the image, to check it."""
    with open(img, "rb") as f, open(out, "wb") as o:
        f.seek(at)
        left = size
        while left:
            b = f.read(min(1 << 20, left))
            if not b:
                break
            o.write(b)
            left -= len(b)


def verify(path, spl, parts, files):
    """Read the image back and check it says what it was asked to say.

    Cheap, and it covers the mistakes that otherwise only show up as a board
    that sits silent after the ROM banner.
    """
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        sector0 = f.read(SECTOR)
        body = f.read(len(spl) - SECTOR)

    if sector0[:PART_TABLE] != spl[:PART_TABLE]:
        sys.exit("verify: sector 0 boot code does not match the SPL")
    if body != spl[SECTOR:]:
        sys.exit("verify: the SPL body in sectors 1.. does not match")
    if sector0[0x1fe:0x200] != b"\x55\xaa":
        sys.exit("verify: no 0x55aa signature in sector 0")

    for i, p in enumerate(parts):
        e = sector0[PART_TABLE + 16 * i:PART_TABLE + 16 * i + 16]
        boot, ptype = e[0], e[4]
        start, count = struct.unpack("<II", e[8:16])
        want = (0x80 if i == 0 else 0, PART_TYPE[p.fs], p.start, p.sectors)
        if (boot, ptype, start, count) != want:
            sys.exit(f"verify: partition {i + 1} reads back as boot={boot:#x} "
                     f"type={ptype:#x} start={start} count={count}, wanted "
                     f"boot={want[0]:#x} type={want[1]:#x} start={want[2]} "
                     f"count={want[3]}")
        if (start + count) * SECTOR > size:
            sys.exit(f"verify: partition {i + 1} runs off the end of the image")

    with tempfile.TemporaryDirectory() as d:
        for i, p in enumerate(parts):
            img = os.path.join(d, f"p{i + 1}.img")
            extract(path, p.start * SECTOR, p.sectors * SECTOR, img)

            if p.fs == "ext4":
                run([tool("e2fsck"), "-f", "-n", img])
                for dest, src in files:
                    out = os.path.join(d, "dumped")
                    stat = run([tool("debugfs"), "-R", f"stat /{dest}", img])
                    if "User:     0   Group:     0" not in stat:
                        sys.exit(f"verify: /{dest} is not owned by root")
                    run([tool("debugfs"), "-R", f"dump /{dest} {out}", img])
                    if open(out, "rb").read() != open(src, "rb").read():
                        sys.exit(f"verify: /{dest} differs from {src}")
                    os.unlink(out)
            elif p.fs == "fat16":
                # Read back by tools/fat.py's reader, which shares no code
                # with its writer. fsck.fat as well, where it is installed.
                if shutil.which("fsck.fat") or shutil.which(
                        "fsck.fat", path="/sbin:/usr/sbin"):
                    run([tool("fsck.fat"), "-n", img])
                got = fat.read_fat(img)
                for dest, src in files:
                    if got.get(dest) != open(src, "rb").read():
                        sys.exit(f"verify: /{dest} differs from {src}")
            elif p.fs.startswith("fat"):
                if shutil.which("fsck.fat") or shutil.which(
                        "fsck.fat", path="/sbin:/usr/sbin"):
                    run([tool("fsck.fat"), "-n", img])
                for dest, src in files:
                    out = os.path.join(d, "copied")
                    run([tool("mcopy"), "-i", img, f"::{dest}", out],
                        env=MTOOLS_ENV)
                    if open(out, "rb").read() != open(src, "rb").read():
                        sys.exit(f"verify: /{dest} differs from {src}")
                    os.unlink(out)
            else:
                n = os.path.getsize(p.source)
                if open(img, "rb").read(n) != open(p.source, "rb").read():
                    sys.exit(f"verify: partition {i + 1} differs from {p.source}")
            os.unlink(img)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("-o", "--out", required=True)
    ap.add_argument("--spl", required=True,
                    help="u-boot-spl.bin, whose sector 0 is the boot stub")
    ap.add_argument("--part", action="append", default=[], metavar="SPEC",
                    help="<type>,<size>[,<source>]; type is one of "
                         "ext4, fat16, fat32, raw; size is <N>M, <N>s or "
                         "'fill'. Repeat for up to four partitions.")
    ap.add_argument("--part-start", type=int, default=2048, metavar="LBA",
                    help="first sector of partition 1 (default 2048)")
    ap.add_argument("--card-sectors", type=int, metavar="N",
                    help="total image size, for a card the image must fit "
                         "exactly; default ends at the last partition")
    ap.add_argument("--spl-load-sectors", type=int, default=128, metavar="N",
                    help="how many sectors the boot stub reads (default 128)")
    ap.add_argument("--label", default="landisk-boot")
    ap.add_argument("files", nargs="*", metavar="DEST=FILE",
                    help="files for the first filesystem partition, e.g. "
                         "boot/zImage=../zImage")
    a = ap.parse_args()

    spl = open(a.spl, "rb").read()
    if spl[0x1fe:0x200] != b"\x55\xaa":
        sys.exit(f"{a.spl}: no 0x55aa in sector 0; this is not the SPL with "
                 "the LANDISK boot stub linked in")
    if len(spl) > a.spl_load_sectors * SECTOR:
        sys.exit(f"{a.spl}: {len(spl)} bytes is more than the "
                 f"{a.spl_load_sectors} sectors the stub reads")
    if a.part_start < a.spl_load_sectors:
        sys.exit(f"partition 1 at LBA {a.part_start} is inside the "
                 f"{a.spl_load_sectors} sectors the stub loads")
    if not a.part:
        sys.exit("give at least one --part")
    if len(a.part) > 4:
        sys.exit("an MBR holds four partitions")

    parts = [Part(s, a.card_sectors) for s in a.part]
    at = a.part_start
    for p in parts:
        at += -at % ALIGN
        p.start = at
        if p.sectors is None:           # 'fill'
            p.sectors = a.card_sectors - at
            if p.sectors <= 0:
                sys.exit("nothing left on the card to fill")
        at = p.start + p.sectors
    if a.card_sectors and at > a.card_sectors:
        sys.exit(f"the partitions end at LBA {at} but the card is "
                 f"{a.card_sectors} sectors")

    files = []
    for pair in a.files:
        if "=" not in pair:
            sys.exit(f"{pair}: expected <path on the card>=<file here>")
        dest, src = pair.split("=", 1)
        dest = dest.strip("/")
        if not dest:
            sys.exit(f"{pair}: empty destination")
        files.append((dest, src))

    fs_parts = [p for p in parts if p.is_fs]
    if files and not fs_parts:
        sys.exit("files were given but no partition has a filesystem")

    with tempfile.TemporaryDirectory() as d:
        root = os.path.join(d, "root")
        os.makedirs(root)
        stage(files, root)

        # The files go in the first filesystem partition, which is the one
        # the SPL reads u-boot.img out of; a second filesystem partition, if
        # a board ever wants one, is made empty.
        empty = os.path.join(d, "empty")
        os.makedirs(empty, exist_ok=True)

        images = {}
        for i, p in enumerate(parts):
            img = os.path.join(d, f"build{i}.img")
            content = root if fs_parts and p is fs_parts[0] else empty
            if p.fs == "ext4":
                mkext4(img, p.sectors, content, a.label)
            elif p.fs.startswith("fat"):
                mkfat(img, p.sectors, content, a.label, p.fs[3:], p.start)
            else:
                mkraw(img, p.sectors, p.source)
            images[i] = img

        table = b"".join(
            part_entry(i == 0, PART_TYPE[p.fs], p.start, p.sectors)
            for i, p in enumerate(parts))
        table += b"\0" * (64 - len(table))

        with open(a.out, "wb") as o:
            o.write(spl[:PART_TABLE] + table + b"\x55\xaa")
            o.write(spl[SECTOR:])
            o.write(b"\0" * (a.part_start * SECTOR - len(spl)))
            for i, p in enumerate(parts):
                o.seek(p.start * SECTOR)
                with open(images[i], "rb") as f:
                    shutil.copyfileobj(f, o)
        if a.card_sectors:
            with open(a.out, "r+b") as o:
                o.truncate(a.card_sectors * SECTOR)

    verify(a.out, spl, parts, files)

    size = os.path.getsize(a.out)
    sha = hashlib.sha256(open(a.out, "rb").read()).hexdigest()
    print(f"  card:    {a.out}")
    print(f"           {size} bytes ({size / MIB:.1f} MiB)"
          f"{'  exactly the card' if a.card_sectors else ''}")
    print(f"           SPL in LBA 0..{(len(spl) + SECTOR - 1) // SECTOR - 1}")
    for i, p in enumerate(parts):
        print(f"           partition {i + 1}: {p}")
    if a.card_sectors and at < a.card_sectors:
        print(f"           unallocated: LBA {at}..{a.card_sectors - 1} "
              f"({(a.card_sectors - at) * SECTOR / MIB:.1f} MiB)")
    print(f"           sha256 {sha}")


if __name__ == "__main__":
    main()
