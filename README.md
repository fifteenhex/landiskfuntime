# landiskfuntime

Bootable disk images for the I-O DATA LANDISK boxes, built from U-Boot, Linux
and smolutils. Write the image to the disk or card, and the box boots to a
shell on its serial console.

Two boards, one image each:

|                  | `hdl`                                                      | `usl5p`                              |
| ---------------- | ---------------------------------------------------------- | ------------------------------------ |
| machine          | LANDISK HDL series                                         | LANDISK USL-5P                       |
| SoC              | SH7751R                                                    | SH7751R                              |
| boots from       | hard disk on an Artop ATP865 IDE controller on PCI         | CompactFlash in the socket on area 5 |
| image is         | the front of the disk: SPL + a 64 MiB boot partition       | SPL + three partitions, about 34 MB  |
| boot partition   | ext4, with the kernel and an initrd in it                  | FAT16, with the kernel in it         |
| root             | an erofs initrd in RAM; a disk root is yours to add behind | two 8 MiB erofs partitions, A and B  |
| U-Boot defconfig | `landisk_defconfig`                                        | `landisk_usl5p_defconfig`            |

Otherwise they are the same board (same CPLD, console on SCIF1, RTC behind
SCIF0's port pins) and run the same kernel.

## What you need

`make toolchain` fetches the pinned cross compiler (kernel.org's crosstool
GCC 16.2.0 for sh4) and checks its sha256. On the host: what a kernel build
needs (`bc`, `bison`, `flex`, `libssl-dev`), what U-Boot's does
(`device-tree-compiler`, `python3-dev`, `swig`, `uuid-dev`), `e2fsprogs`
(for the HDL's ext4), `erofs-utils`, `meson` and `ninja` (tarwak), `git`,
`curl`, `gzip` and `python3`. The FAT partition is written by `tools/fat.py`,
so `mtools` and `dosfstools` are not needed.

The trees an image is built from are listed in `landiskfuntime.repos`, with
the exact commit of each in `landiskfuntime.lock`. `make import` clones them
into `./src` at those commits; `make check`, which every build runs, stops if
a tree is on another commit or has changes (`PINS=warn` to build anyway).

* **`src/u-boot`** - with the LANDISK port: the SPL carrying the boot stub the
  ROM jumps to, `landisk_defconfig` and `landisk_usl5p_defconfig`.
* **`src/linux`** - with `landisk_defconfig`, which has both the PCI IDE
  controller and the CF window. The build takes the kernel, the UAPI headers
  and nolibc out of it with `git archive`, so an objects-only clone is
  enough: `make import LINUX_CHECKOUT=no LINUX_REFERENCE=<a linux clone>`.
* **`src/smolutils`** - the root filesystem, with `src/nolibc-extensions` and
  `src/tarwak` (built with meson the first time).
* **`src/smolwebui`** and **`src/smolbus`** - the box's web interface and the
  message bus under it. Set `SMOLWEBUI_DIR` empty for a card without them.
* **`src/smolmqtt`** - bridged, serial2mqtt, beacon and file2mqtt, with
  **`src/nanopb`** for bridged's protobuf messages.

Any of them can be pointed at a tree of your own in `config.mk`. `make import`
only touches `./src`; a tree elsewhere is checked against its pin, never
moved.

## Building

```
cp config.mk.example config.mk
$EDITOR config.mk           # only where things are on this machine
make toolchain              # the pinned cross compiler, checked by sha256
make import                 # the trees, at the commits in the lock, into ./src
make kernel                 # the pinned kernel, exported and built out of tree
make BOX=usl5p uboot-usl5p cards            # the card every USL-5P runs
```

`boxes/<name>.mk` says what goes on a card: which board it is, what it starts
at boot and which broker it reports to. Every USL-5P runs `boxes/usl5p.mk`
and names itself after its MAC. Each box builds in `$(O)/<box>/`; what boxes
share (kernel, U-Boot, component tarballs) is in `$(O)`. See `boxes/README`.

### Every input is pinned

* **Sources**: `landiskfuntime.repos` says what to track (a branch, or a
  commit until the branch has it); `landiskfuntime.lock` holds the exact
  commit of each. `make import` and `make check` follow the lock; `make
  update` moves branches to their tips and rewrites the lock, which is then
  committed. `make pins` says whether the trees are on their commits.
* **nolibc** has a pin of its own in the manifest; it and the UAPI headers
  come out of the kernel's repository by `git archive`.
* **The kernel** is exported from its pin and built out of tree. Subtrees it
  does not build (other architectures, GPU, media, ...) are exported as their
  Kconfig and Makefiles only: about 700 MB instead of 1450.
* **The compiler** is pinned by the tarball's sha256; `make toolchain-verify`
  compares an installed one with it.
* **Time**: `SOURCE_DATE_EPOCH` is the date of the last commit to the
  manifest, and goes to U-Boot, the kernel (`KBUILD_BUILD_*`), smold and the
  FAT partition.

`make repro-check BOX=<name>` builds a card twice from clean and compares
them byte for byte; `make release BOX=<name>` packages one with a MANIFEST of
everything that went into it; `make BOX=<name> qemu-check` boots it under
QEMU as far as U-Boot and checks the command line it would boot with.

### Rebuilding later

Everything a card is made from is named in this repository:

* the sources, at the commits in `landiskfuntime.lock`. Each entry's `url` is
  its public repository where there is one; a commit not public yet is taken
  from its `mirror`, and `make import` says so. `make public` lists what is
  and is not public, and each release's MANIFEST records it. Private
  repositories need git credentials that can read them (the CI workflow takes
  a token from the `SMOL_CI_TOKEN` secret); without them the mirror is used;
* the cross compiler, by URL and sha256; keep a copy of the tarball with the
  releases, since kernel.org may not keep it;
* every box's settings, in `boxes/`;
* the fake ROM `make qemu-check` boots through, as source in
  `tools/qemu-ipl/`;
* the host that last built everything, in `BUILD-HOST`, and in each release's
  MANIFEST the host that built it.

So `git clone`, `make toolchain import kernel`, then
`make BOX=<box> uboot-usl5p cards qemu-check`. If a newer host will not build
it, recreate the one in `BUILD-HOST`. A rebuild is from the same sources the
same way; it is not guaranteed to be the same bytes as an old release.

## What is on an image

SH-IPL+g, the ROM monitor in the board's flash, reads LBA 0 of the disk into
RAM at 0x8c200000 and jumps there. So sector 0 is both code and partition
table, and the SPL continues in the sectors its stub reads:

```
 LBA 0 ──────┬──────────────────────────────────────────────┐
             │ sector 0 of u-boot-spl.bin: the boot stub,   │ ← the ROM reads
             │ with the partition table at 0x1be and the    │   this sector
             │ 0x55aa at 0x1fe                              │   and jumps to it
 LBA 1 ──────┼──────────────────────────────────────────────┤
             │ the rest of u-boot-spl.bin (13-15 KiB)       │
 LBA 128 ────┼──────────────────────────────────────────────┤ ← the stub stops
             │ unused; no partition may start below 128     │   here
 LBA 2048 ───┴──────────────────────────────────────────────┘
```

### usl5p

```
Device    Boot   Start      End  Sectors   Size  Id  Type
img1      *       2048    34815    32768  16.0M  0e  FAT16 (LBA)
img2             34816    51199    16384   8.0M  83  Linux
img3             51200    67583    16384   8.0M  83  Linux
```

* **partition 1, FAT16** - `/u-boot.img`, `/u-boot.env`, `/boot/zImage`.
  FAT because anything can write it, and the SPL's FAT reader is 2 KiB
  smaller than its ext4 one, which matters in 127 sectors.
* **partitions 2 and 3** - the read-only erofs root, written to the partition
  raw. An update goes into the one that is not running, and `rootdev` in
  `/u-boot.env` says which boots. They are identical as built.
* The image ends there, so it fits any card; the rest of the card is left
  unallocated. `CARD_SECTORS_usl5p` pads the image to a whole card.

### hdl

```
Device    Boot   Start      End  Sectors   Size  Id  Type
img1      *       2048   133119   131072  64.0M  83  Linux (ext4)
```

`/u-boot.img`, `/u-boot.env`, `/boot/zImage` and `/boot/initrd.gz`. The image
ends with the partition; root and data partitions go behind it with `fdisk`,
which only rewrites bytes 0x1be..0x1ff of sector 0 and leaves the SPL's code
alone. The root is the initrd, unpacked into `/dev/ram0`, so the box boots
before any of those partitions exist.

### The boot chain

| step                                  | finds its payload by                          |
| ------------------------------------- | --------------------------------------------- |
| SH-IPL+g ROM → boot stub              | LBA 0, hardwired in the ROM                   |
| boot stub → SPL                       | LBA 1..127                                    |
| SPL → `u-boot.img`                    | partition table, then FAT or ext4 by filename |
| U-Boot → `u-boot.env`, kernel, initrd | the boot partition, by filename               |

## Using it

```
dd if=out/usl5p/usl5p.img of=/dev/sdX bs=1M conv=fsync status=progress
```

Connect a terminal at **9600 8N1** (the ROM's speed, which U-Boot and the
kernel keep) and power on:

```
SH-IPL+g ...                    the ROM
U-Boot SPL ...                  sector 0, then the rest of itself
U-Boot 2027.01 ...              out of /u-boot.img
...
Run /sbin/init as init process
smolsh / >
```

`smolinit.securetty` is set for the serial console, so `su` there needs no
code; over telnet it asks for a one-off code printed on the console. Take it
out for anything that is not a bench.

### Updating a USL-5P in place

From the box's own shell, write the new root over the partition that is not
running and point `rootdev` at it:

```
su                                          # the serial console is a securetty
tftp -g -r rootfs.erofs -l /dev/sda3 <server>   # the root that is NOT running
mkdir /tmp/m ; mount -t vfat /dev/sda1 /tmp/m
tftp -g -r u-boot.env -l /tmp/m/u-boot.env <server>   # with rootdev=/dev/sda3
umount /tmp/m ; reboot
```

`tftp` can write straight to the partition because a block device ignores
`O_TRUNC`. `/sbin/blkwak write /dev/sda3 <file>` does the same from a file
(`-v` verifies). If the new root does not come up, put the old `u-boot.env`
back, or at the U-Boot prompt `setenv rootdev /dev/sda2; boot`.

The root is read only, so mount points go under `/tmp`. `su` takes a moment;
a command sent straight after it can still run unprivileged.

### Replacing the kernel from U-Boot

U-Boot can write its own boot partition:

```
dhcp ; setenv serverip <server>
tftpboot 0x8e900000 zImage
fatwrite ide 0:1 0x8e900000 /boot/zImage ${filesize}      # usl5p
ext4write ide 0:1 0x8e900000 /boot/zImage ${filesize}     # hdl
```

Load below 0x8f000000; above it is reserved.

## Pitfalls

* **Sector 0 is code.** `sfdisk`, `fdisk` and `parted` can write a fresh MBR
  bootstrap over the SPL's boot stub, and the box then stops after the ROM
  banner. `tools/mkcard.py` builds sector 0 itself and checks afterwards that
  the bytes below the partition table still match the SPL.
* **Partition 1 may not start below LBA 128**, inside the sectors the stub
  reads.
* **`metadata_csum` must be off** on an ext4 boot partition, or U-Boot's ext4
  writer fails with `** Error ext4fs_write() **`. `mkcard.py` passes
  `-O ^64bit,^metadata_csum`.
* **A FAT-reading SPL needs a bigger early malloc pool.** `struct fat_itr`
  embeds a 64 KiB cluster buffer and the SPL's simple allocator never frees,
  so loading `u-boot.img` takes 128 KiB. `landisk_usl5p_defconfig` asks for
  0x40000 (high water mark 0x21e90).
* **The kernel command line is 2048 characters** with the pinned kernel
  ("sh: raise COMMAND_LINE_SIZE to 2048"; mainline's is 512) and is truncated
  silently. The build checks the generated environment against `CMDLINE_MAX`.

## What a root says about itself

Every root has `/etc/version`: the commit of each component that went into
it, and the sha256 of every file.

```
boards   hdl usl5p
sources  2026-12-30

# component       commit   state     branch
smolutils         defe566  clean     master
smolmqtt          929f872  clean     master
landiskfuntime    8cb0021  clean     intern-repos-20261203
...

3f2a...  /bin/beacon
...
```

There is no build timestamp in it, so the same sources give the same root;
`sources` is the newest component commit date. `state` says `modified` when a
component was built from a tree with uncommitted changes. The kernel and
U-Boot report their own versions (`/proc/version`, U-Boot's banner).
`STAMP=` empty leaves the file out.

## Starting things on the box

smolsh has no `&`; `keeper` starts a program in the background:

```
su
keeper /bin/smolwebui_console <broker> MVME147=<topic>
```

To start one at boot, add it to `MINIONS` in the box file (smold's form:
commas for spaces).

Serial consoles are bridged by smolmqtt's `bridged`, which the USL-5P image
starts at boot. It reports the box's USB-serial adapters and runs a
`serial2mqtt` on one when asked:

```
bridgectl <broker> list
bridgectl <broker> up <box> usb:3-1 <topic> <baud> [pace_ms]
bridgectl <broker> down <box> <topic>
```

Nothing is bridged at boot; after a reboot the bridges are asked for again.
See smolmqtt's README.

`smolwebui_console` puts bridged consoles on the box's web page, with a
keyboard: it subscribes to `<topic>/rx` and sends keystrokes to
`<topic>/tx`. Input starts locked; a toggle on the page unlocks it.

## Where things are

```
Makefile              the build; one rule builds either board's image
config.mk.example     the build machine's settings
boxes/                what goes on each card
landiskfuntime.repos  the sources; landiskfuntime.lock, their commits
tools/repos.py        import, pins, lock, public
tools/mkcard.py       assembles and then verifies a card image
tools/fat.py          writes the FAT16 boot partition
tools/stamp.py        writes /etc/version
tools/qemucheck.py    make qemu-check; tools/qemu-ipl is the fake ROM
tools/reprocmp.py     make repro-check's comparison
ci/config.mk          the configuration the CI workflow builds with
.github/workflows/    builds the USL-5P image on a runner from scratch
```
