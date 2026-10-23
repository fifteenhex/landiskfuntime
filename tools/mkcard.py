#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Build a bootable LANDISK disk image.

The layout is not ours to choose: SH-IPL+g, the ROM monitor in the board's
flash, reads LBA 0 of the disk it booted from into RAM and jumps there. So
sector 0 is both code and partition table, the SPL's own boot stub, and the
rest of the SPL follows it in the sectors the stub reads. Only then does
anything resembling a normal disk start.

    LBA 0           sector 0 of u-boot-spl.bin: the stub the ROM jumps to,
                    with our partition table merged into its last 66 bytes
    LBA 1..127      the rest of u-boot-spl.bin (the stub reads 127 sectors)
    LBA 128..2047   unused; the first partition may not start below 128
    LBA 2048..      partition 1, ext4: u-boot.img, u-boot.env, boot/

u-boot.img is found in that filesystem by name, by an SPL that has ext4 and
the DOS partition table linked into it, so nothing above is a fixed offset
except the SPL itself. See README.md.

Two details are not obvious and both will cost an afternoon if missed:

  * mke2fs must leave metadata_csum off, or U-Boot's own ext4 writer cannot
    update the files in this partition and `ext4write` fails with
    "** Error ext4fs_write() **" - which is how a kernel is replaced on a
    board whose only other input is a serial console.

  * sfdisk and friends write a fresh MBR bootstrap, which here is the SPL's
    boot code. That is why this builds sector 0 itself, and why it checks
    afterwards that the bytes below the partition table still match the
    SPL they came from.
"""
import argparse
import hashlib
import os
import shutil
import struct
import subprocess
import sys
import tempfile

SECTOR = 512
PART_TABLE = 0x1be          # where the four 16-byte entries live in sector 0
PART_TYPE_LINUX = 0x83


def tool(name):
    """mke2fs and friends are in /sbin, which is not always on PATH."""
    return shutil.which(name) or shutil.which(name, path="/sbin:/usr/sbin") or name


def chs(lba):
    """A CHS triple for tools that still look at one; LBA is what is used."""
    return bytes((0xfe, 0xff, 0xff))


def part_entry(bootable, ptype, start, count):
    return struct.pack("<B3sB3sII", 0x80 if bootable else 0, chs(start), ptype,
                       chs(start + count - 1), start, count)


def stage(files, root):
    """Copy <path on the card>=<file here> pairs into a staging directory."""
    for pair in files:
        if "=" not in pair:
            sys.exit(f"{pair}: expected <path on the card>=<file here>")
        dest, src = pair.split("=", 1)
        dest = dest.lstrip("/")
        if not dest:
            sys.exit(f"{pair}: empty destination")
        out = os.path.join(root, dest)
        os.makedirs(os.path.dirname(out) or root, exist_ok=True)
        shutil.copyfile(src, out)
        print(f"  card:    /{dest} from {src} ({os.path.getsize(src)} bytes)")


def mkext4(part_img, sectors, root, label):
    """An ext4 U-Boot can both read and write. See the note at the top."""
    subprocess.run([tool("mke2fs"), "-q", "-F", "-t", "ext4",
                    "-O", "^64bit,^metadata_csum",
                    "-E", "root_owner=0:0",
                    "-L", label, "-d", root, part_img,
                    f"{sectors // 2}k"], check=True)


def own_by_root(part_img, root):
    """Hand everything to root.

    mke2fs -d copies the staging tree's ownership, so a card built by an
    ordinary user carries that user's numeric uid - which means nothing on
    the box and is one more thing to wonder about when a file there cannot be
    written. Nothing here needs a privileged build to avoid that: debugfs
    will set the fields.
    """
    paths = []
    for dirpath, dirnames, filenames in os.walk(root):
        rel = os.path.relpath(dirpath, root)
        for name in sorted(dirnames) + sorted(filenames):
            paths.append("/" + os.path.normpath(os.path.join(rel, name)))
    script = "".join(f"sif {p} uid 0\nsif {p} gid 0\n" for p in paths)
    r = subprocess.run([tool("debugfs"), "-w", "-f", "-", part_img],
                       input=script, capture_output=True, text=True)
    if r.returncode:
        sys.exit(f"debugfs could not set ownership:\n{r.stdout}{r.stderr}")
    return paths


def verify(path, spl, part_start, part_sectors, files):
    """Read the image back and check it says what it was asked to say.

    Cheap, and it covers the mistakes that otherwise only show up as a board
    that sits silent after the ROM banner.
    """
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        sector0 = f.read(SECTOR)
        f.seek(SECTOR)
        body = f.read(len(spl) - SECTOR)

    if sector0[:PART_TABLE] != spl[:PART_TABLE]:
        sys.exit("verify: sector 0 boot code does not match the SPL")
    if body != spl[SECTOR:]:
        sys.exit("verify: the SPL body in sectors 1.. does not match")
    if sector0[0x1fe:0x200] != b"\x55\xaa":
        sys.exit("verify: no 0x55aa signature in sector 0")

    e = sector0[PART_TABLE:PART_TABLE + 16]
    boot, ptype = e[0], e[4]
    start, count = struct.unpack("<II", e[8:16])
    if (boot, ptype, start, count) != (0x80, PART_TYPE_LINUX,
                                       part_start, part_sectors):
        sys.exit(f"verify: partition 1 reads back as boot={boot:#x} "
                 f"type={ptype:#x} start={start} count={count}")
    if (start + count) * SECTOR > size:
        sys.exit("verify: partition 1 runs off the end of the image")

    with tempfile.TemporaryDirectory() as d:
        part = os.path.join(d, "part1.img")
        with open(path, "rb") as f, open(part, "wb") as o:
            f.seek(start * SECTOR)
            left = count * SECTOR
            while left:
                b = f.read(min(1 << 20, left))
                if not b:
                    break
                o.write(b)
                left -= len(b)
        r = subprocess.run([tool("e2fsck"), "-f", "-n", part],
                           capture_output=True, text=True)
        if r.returncode:
            sys.exit(f"verify: e2fsck says the filesystem is bad:\n{r.stdout}")
        for pair in files:
            dest, src = pair.split("=", 1)
            dest = "/" + dest.lstrip("/")
            r = subprocess.run([tool("debugfs"), "-R", f"stat {dest}", part],
                               capture_output=True, text=True)
            if "User:     0   Group:     0" not in r.stdout:
                sys.exit(f"verify: {dest} is not owned by root:\n"
                         + "\n".join(r.stdout.splitlines()[:3]))
            out = os.path.join(d, "dumped")
            r = subprocess.run([tool("debugfs"), "-R", f"dump {dest} {out}", part],
                               capture_output=True, text=True)
            if not os.path.exists(out) or \
                    open(out, "rb").read() != open(src, "rb").read():
                sys.exit(f"verify: {dest} is not in the image, or differs "
                         f"from {src}")
            os.unlink(out)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("-o", "--out", required=True)
    p.add_argument("--spl", required=True,
                   help="u-boot-spl.bin, whose sector 0 is the boot stub")
    p.add_argument("--uboot", required=True,
                   help="u-boot.img, installed as /u-boot.img")
    p.add_argument("--part-start", type=int, default=2048, metavar="LBA",
                   help="first sector of partition 1 (default 2048)")
    p.add_argument("--part-sectors", type=int, metavar="N",
                   help="size of partition 1; default fills --card-sectors")
    p.add_argument("--card-sectors", type=int, metavar="N",
                   help="total image size, for a card the image must fit "
                        "exactly; default ends at the partition")
    p.add_argument("--spl-load-sectors", type=int, default=128, metavar="N",
                   help="how many sectors the boot stub reads (default 128)")
    p.add_argument("--label", default="landisk-boot")
    p.add_argument("files", nargs="*", metavar="DEST=FILE",
                   help="more files for the partition, e.g. boot/zImage=../zImage")
    a = p.parse_args()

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

    if a.part_sectors:
        part_sectors = a.part_sectors
    elif a.card_sectors:
        part_sectors = a.card_sectors - a.part_start
    else:
        sys.exit("give --part-sectors, --card-sectors, or both")
    if part_sectors <= 0:
        sys.exit("partition 1 has no room")
    if a.card_sectors and a.part_start + part_sectors > a.card_sectors:
        sys.exit(f"partition 1 ends at LBA {a.part_start + part_sectors} "
                 f"but the card is {a.card_sectors} sectors")

    files = [f"u-boot.img={a.uboot}"] + a.files

    with tempfile.TemporaryDirectory() as d:
        root = os.path.join(d, "root")
        os.makedirs(root)
        stage(files, root)
        part = os.path.join(d, "part1.img")
        mkext4(part, part_sectors, root, a.label)
        own_by_root(part, root)

        table = part_entry(True, PART_TYPE_LINUX, a.part_start, part_sectors)
        with open(a.out, "wb") as o:
            o.write(spl[:PART_TABLE] + table + b"\0" * 48 + b"\x55\xaa")
            o.write(spl[SECTOR:])
            o.write(b"\0" * (a.part_start * SECTOR - len(spl)))
            with open(part, "rb") as f:
                shutil.copyfileobj(f, o)
        if a.card_sectors:
            with open(a.out, "r+b") as o:
                o.truncate(a.card_sectors * SECTOR)

    verify(a.out, spl, a.part_start, part_sectors, files)

    size = os.path.getsize(a.out)
    sha = hashlib.sha256(open(a.out, "rb").read()).hexdigest()
    print(f"  card:    {a.out}")
    print(f"           {size} bytes ({size / (1 << 20):.1f} MiB)"
          f"{'  exactly the card' if a.card_sectors else ''}")
    print(f"           SPL in LBA 0..{(len(spl) + SECTOR - 1) // SECTOR - 1}, "
          f"partition 1 at LBA {a.part_start}, {part_sectors} sectors "
          f"({part_sectors / 2048:.1f} MiB)")
    print(f"           sha256 {sha}")


if __name__ == "__main__":
    main()
