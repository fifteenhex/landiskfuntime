# landiskfuntime

Bootable disk images for the I-O DATA LANDISK boxes, built from U-Boot, Linux
and smolutils. Point it at three checkouts, run `make world`, write the image
to the disk, and the box boots to a shell on its serial console.

Two boards, one image each:

| | `hdl` | `usl5p` |
|---|---|---|
| machine | LANDISK HDL series | LANDISK USL-5P |
| SoC | SH7751R | SH7751R |
| boots from | hard disk on an Artop ATP865 IDE controller on PCI | CompactFlash in the socket on area 5 |
| image is | the front of the disk: SPL + a 64 MiB boot partition | the whole card, sized to it exactly |
| boot partition | ext4, with the kernel and an initrd in it | FAT16, with the kernel in it |
| root | an erofs initrd in RAM; a disk root is yours to add behind | two 8 MiB erofs partitions, A and B |
| U-Boot defconfig | `landisk_defconfig` | `landisk_usl5p_defconfig` |

They are otherwise the same box - same CPLD, same console on SCIF1, same RTC
behind SCIF0's port pins - and they run the same kernel.

## What you need

The cross compiler is not one of them: `make toolchain` fetches the pinned
one (kernel.org's crosstool GCC 16.2.0 for sh4) and checks its sha256. On the
host: what a kernel build needs (`bc`, `bison`, `flex`, `libssl-dev`), what
U-Boot's does (`device-tree-compiler`, `python3-dev`, `swig`, `uuid-dev`),
`e2fsprogs` (`mke2fs`, `e2fsck`, `debugfs`, for the HDL's ext4), `erofs-utils`
(`mkfs.erofs`), `meson` and `ninja` (tarwak), `git`, `curl`, `gzip`,
`python3`. The USL-5P's FAT boot partition is written by `tools/fat.py`, so
`mtools` and `dosfstools` are not needed for it.

The trees an image is built from are in `landiskfuntime.repos`, and the exact
commit of each in `landiskfuntime.lock`. `make import` clones them into
`./src` at those commits; `make check`, which every build runs, stops if a
tree is on another commit or has changes in it (`PINS=warn` to build anyway).
A pin is a branch when everything needed is on that branch, and a commit
until it is; the lock is what makes a branch pin repeatable.

* **`src/u-boot`** - with the LANDISK port: the SPL carrying the boot stub the
  ROM jumps to, `landisk_defconfig` and `landisk_usl5p_defconfig`. The USL-5P
  needs the `ide` driver's devicetree binding as well, without which U-Boot
  binds no IDE device at all and never sees the CompactFlash.
* **`src/linux`** - with `landisk_defconfig`. One kernel serves both boards:
  the LANDISK is a legacy SH board with no devicetree to match a model to, and
  the defconfig has both the PCI IDE controller and the CF window in it. The
  root's build takes two things from this repository by `git archive`, with
  no checkout and no kernel build: the UAPI headers at the kernel's pin, and
  nolibc at a pin of its own (the `nolibc:` section of the manifest says
  why). So `make import LINUX_CHECKOUT=no LINUX_REFERENCE=<a linux clone>`
  is enough for everything but `make kernel`, and costs kilobytes.
* **`src/smolwebui`** and **`src/smolbus`** - the box's web interface and the
  message bus under it. `make smolwebui` builds both for sh4 and the root
  takes the tarwak tarballs their builds produce, whole: they already have
  the paths and the modes right, so there is nothing to restage. Set
  `SMOLWEBUI_DIR` empty for a card without them.
* **`src/smolmqtt`** - bridged, serial2mqtt and the other bridges, which
  the USL-5P needs to carry the other boards' consoles; **`src/nanopb`** is
  the protobuf runtime bridged's messages need.
* **`src/smolutils`** - the root filesystem, built here rather than taken as a
  file somebody made earlier, with `src/nolibc-extensions` and `src/tarwak`
  (built with meson the first time). Anything else that should be in the
  root goes in `ROOT_EXTRA`: the root is read only and there is no package
  manager, so that list is the only way a program gets onto a box.

Any of them can be pointed at a tree of your own in `config.mk`.
`make import` only ever touches `./src`; a tree elsewhere is checked against
its pin and never moved.

## Building

```
cp config.mk.example config.mk
$EDITOR config.mk           # only where things are on this machine
make toolchain              # the pinned cross compiler, checked by sha256
make import                 # the trees, at the commits in the lock, into ./src
make kernel                 # the pinned kernel, exported and built out of tree
make BOX=usl5p uboot-usl5p cards            # the card every USL-5P runs
```

`boxes/<name>.mk` says what goes on a card: which board it is, what it
starts at boot, which broker it reports to. Every USL-5P runs the one image
`boxes/usl5p.mk` and names itself after its MAC.
They are committed, so a card can be rebuilt from this repository alone;
`config.mk` says only where things are on the machine doing the build. Each
box builds in `$(O)/<box>/`, and what boxes share (kernel, U-Boot, component
tarballs) in `$(O)`. See `boxes/README`.

### Every input is pinned

* **Sources**: `landiskfuntime.repos` says what to track (a branch, or a
  commit until the branch has it); `landiskfuntime.lock` holds the exact
  commit of each. `make import` and `make check` follow the lock, so a branch
  that moves changes nothing until `make update` moves to its tip and
  rewrites the lock, which is then committed. `make pins` says whether the
  trees the build will use are on their commits.
* **nolibc** is pinned apart from the kernel (see the manifest), and nolibc
  and the UAPI headers come out of the kernel's repository by `git archive`.
* **The kernel** is exported from its pin by `git archive` and built out of
  tree, so the checkout, if there is one, cannot get in. Big subtrees it does
  not build (other architectures, GPU, media, ...) are exported as their
  Kconfig and Makefiles only: about 700 MB instead of 1450.
* **The compiler** is kernel.org's crosstool 16.2.0 for sh4, pinned by the
  tarball's sha256; `make toolchain-verify` compares an installed one with
  it.
* **Time**: `SOURCE_DATE_EPOCH` is the date of the last commit to the
  manifest, and goes to U-Boot, the kernel (`KBUILD_BUILD_*`), smold and the
  FAT partition.

`make repro-check BOX=<name>` builds a card twice from clean and compares
them byte for byte; `make release BOX=<name>` packages one with a MANIFEST of
everything that went into it.

The USL-5P's image ends with its last partition, about 34 MB, so the same
image fits any card; `CARD_SECTORS_usl5p` pads it to a whole card for
anybody who wants the rest zeroed.

### Building it again in a few years

Everything a card is made from is named in this repository and kept
somewhere that is not the machine that built it:

* the sources, at the commits in `landiskfuntime.lock`. Each entry's url is
  its public repository where there is one, and the goal is every locked
  commit there; until then its `mirror`, the bench's gitolite, has it, and
  `make import` says each time it takes one from there. `make public` lists
  what is and is not public yet, and each release's MANIFEST records it.
  Some repositories are private on GitHub for now: git credentials that can
  read them (the CI workflow takes a token from the `SMOL_CI_TOKEN` secret)
  get them from there, and without credentials the mirror is used;
* the cross compiler, by URL and sha256 (`make toolchain`); keep a copy of
  the tarball with the releases, since kernel.org may not keep it forever;
* every box's settings, in `boxes/`;
* the fake ROM `make qemu-check` boots through, as source in
  `tools/qemu-ipl/`;
* the host that last built everything, in `BUILD-HOST`, and in each
  release's `MANIFEST` the host and every commit that built that release.

So `git clone`, `make toolchain import kernel`, then
`make BOX=<box> uboot-usl5p cards qemu-check` is the whole of it. If a newer
host will not build it, recreate the one in `BUILD-HOST`.

The images are not guaranteed to be the same bytes as an old release, only
to be built from the same sources the same way. `make repro-check` says
whether two builds on one host come out identical, as a diagnostic.

## What is on an image

The start of one is not ours to choose. SH-IPL+g, the ROM monitor in the
board's flash, reads LBA 0 of the disk it booted from into RAM at 0x8c200000
and jumps there with nothing passed. So sector 0 is both code and partition
table, and the SPL continues in the sectors its own stub reads:

```
 LBA 0 ──────┬──────────────────────────────────────────────┐
             │ sector 0 of u-boot-spl.bin: the boot stub,   │ ← the ROM reads
             │ with our partition table at 0x1be and the    │   THIS sector
             │ 0x55aa at 0x1fe                              │   and jumps to it
 LBA 1 ──────┼──────────────────────────────────────────────┤
             │ the rest of u-boot-spl.bin (13-15 KiB)       │
 LBA 128 ────┼──────────────────────────────────────────────┤ ← the stub stops
             │ unused; no partition may start below 128     │   here
 LBA 2048 ───┴──────────────────────────────────────────────┘
```

From there the two boards differ, because what they boot from differs.

### usl5p - 125184 sectors, the whole card

```
Device    Boot   Start      End  Sectors   Size  Id  Type
img1      *       2048    34815    32768  16.0M  0e  FAT16 (LBA)
img2             34816    51199    16384   8.0M  83  Linux
img3             51200    67583    16384   8.0M  83  Linux
                67584   125183    57600  28.1M      unallocated
```

* **partition 1, FAT16** - `/u-boot.img`, `/u-boot.env`, `/boot/zImage`. FAT
  because anything can write one, and because the SPL is 2 KiB smaller for
  reading FAT than ext4, which counts when it has to fit in 127 sectors.
* **partitions 2 and 3** - a read-only erofs root each, written to the
  partition raw rather than as a file in a filesystem. Two of them so that an
  update has somewhere to go: it is written into whichever one is not running,
  and `rootdev` in `/u-boot.env` says which the box boots. They are identical
  as built.
* **the rest** is left unallocated on purpose. It is the owner's, and a
  partition table that claimed it would have to be rewritten to use it.

### hdl - the front of a disk

```
Device    Boot   Start      End  Sectors   Size  Id  Type
img1      *       2048   133119   131072  64.0M  83  Linux (ext4)
```

`/u-boot.img`, `/u-boot.env`, `/boot/zImage` and `/boot/initrd.gz`. The image
ends with the partition and says nothing about the rest of the disk; root and
data partitions go behind it with `fdisk`, which is safe because `fdisk` only
rewrites bytes 0x1be..0x1ff of sector 0 and leaves the SPL's code below that
alone. The root here is the initrd, unpacked into `/dev/ram0`, so the box
boots to a shell before any of those partitions exist.

In both cases `u-boot.img` is found in partition 1 by name, by an SPL that has
a filesystem reader and the DOS partition table linked into it, so nothing
past sector 0 is at a fixed offset.

The boot chain, and what each step is allowed to assume:

| step | finds its payload by | fixed? |
|---|---|---|
| SH-IPL+g ROM → boot stub | LBA 0, hardwired in the ROM | yes, unavoidable |
| boot stub → SPL | LBA 1..127 | yes, but self-contained |
| SPL → `u-boot.img` | partition table, then FAT or ext4 by filename | no |
| U-Boot → `u-boot.env`, kernel, initrd | ext4 by filename | no |

On the USL-5P the root is partition 2 or 3, mounted read-only straight off the
card; on the HDL it is an erofs loaded as a classic initrd and unpacked into
`/dev/ram0`, so nothing beyond the boot partition has to exist there for the
box to come up.

## Using it

```
dd if=out/usl5p.img of=/dev/sdX bs=1M conv=fsync status=progress
```

Put the card or disk back, connect a terminal at **9600 8N1** - not a choice,
it is what the ROM talks at, and the kernel inherits it so one terminal sees
the whole boot - and power on. You should get:

```
SH-IPL+g ...                    the ROM
U-Boot SPL ...                  sector 0, then the rest of itself
U-Boot 2026.07 ...              out of /u-boot.img
Bus 0: OK
  Device 0: Model: ...          the disk, found by U-Boot itself
...
Run /sbin/init as init process
smolsh / >
```

`smolinit.securetty` is set for the serial console in the generated
`u-boot.env`, which is what gets you a root shell on a box whose only other
way in is the network. Take it out for anything that is not a bench.

### Updating a USL-5P in place

Which is what the two root partitions are for, and it is three steps from the
box's own shell:

```
su                                          # the serial console is a securetty
tftp -g -r rootfs.erofs -l /dev/sda3 <server>   # the root that is NOT running
mkdir /tmp/m ; mount -t vfat /dev/sda1 /tmp/m
tftp -g -r u-boot.env -l /tmp/m/u-boot.env <server>   # with rootdev=/dev/sda3
umount /tmp/m ; reboot
```

`tftp` writes straight to the partition because it opens its local file with
`O_TRUNC`, which a block device ignores - so there is no need for `dd`, which
smolutils does not have. If the new root does not come up, put the old
`u-boot.env` back.

Two things to know: the root is read only, so mount points have to be under
`/tmp`, and `su` takes a moment - a privileged command issued in the same
breath can still run in the unprivileged shell.

### Switching a USL-5P to its other root

`/u-boot.env` on the card's FAT partition says which root is booted:

```
rootdev=/dev/sda2
rootargs=ro rootfstype=erofs rootwait
```

Change it to `sda3` and the box boots the other one at the next start. That
file is a plain text file on a FAT partition, so it can be edited from
anything - including U-Boot itself, with `fatwrite`, and the box's own Linux.
An update therefore means: write a new erofs over the partition that is not
running, change that line, reboot - and if it does not come up, change the
line back.

### Changing a box that already boots

U-Boot on these boards can write its own boot partition, so there is no need
to take the card out again:

```
dhcp ; setenv serverip 192.168.2.1
tftpboot 0x8e900000 zImage
ext4write ide 0:1 0x8e900000 /boot/zImage ${filesize}
```

`0x8f000000` and above is reserved - U-Boot says "Reading file would overwrite
reserved memory" - so load to `0x8e900000`.

## Traps already paid for

* **Sector 0 is code.** `sfdisk`, `fdisk` and `parted` write a fresh MBR
  bootstrap, which here is the SPL's boot stub: partition the image with one
  of those afterwards and the box goes silent after the ROM banner. That is
  why `tools/mkcard.py` builds sector 0 itself and checks, after writing, that
  the bytes below the partition table still match the SPL they came from.
* **Partition 1 may not start below LBA 128**, which is inside the sectors the
  stub reads. 2048 is the default and leaves nearly a megabyte spare.
* **`metadata_csum` must be off** on the boot partition, or U-Boot's ext4
  writer fails with `** Error ext4fs_write() **` and a box can no longer
  replace its own kernel. `mkcard.py` passes `-O ^64bit,^metadata_csum`.
* **The HDL's image is not a whole disk.** It ends with the boot partition;
  add root and data partitions behind it with `fdisk`, starting after it.
* **A FAT-reading SPL needs a bigger early malloc pool.** `struct fat_itr`
  embeds a 64 KiB cluster buffer and the SPL's simple allocator has no
  working `free()`, so the two reads it takes to load `u-boot.img` want
  128 KiB and a 64 KiB pool dies with `alloc space exhausted`.
  `landisk_usl5p_defconfig` asks for 0x40000; the measured high water mark is
  0x21e90.

## What a root says about itself

Every root carries `/etc/version`: the commit of each component that went
into it, and the sha256 of every file.

```
boards   hdl usl5p
sources  2026-11-18

# component       commit   state     branch
smolutils         bd134c1  clean     origin/master
smolbus           aacc900  clean     intern-registry-race-20261025
smolwebui         c796d56  clean     intern-console-20261118
smolmqtt          602b99a  clean     master
landiskfuntime    0a1b2c3  clean     main

3f2a...  /bin/beacon
...
```

Without it a box cannot be asked what it is running: these roots are
read-only, have no package manager and until now had no `/etc` at all.
Working it out afterwards means rebuilding candidate trees of every
component and comparing binary hashes until something matches, which on
the USL-5P took four builds to establish that its smolutils was master as
of three weeks earlier. Now `cat /etc/version` answers it, and
`sha256sum /bin/ls` can be checked against the list.

There is **no build timestamp in it on purpose**. A wall clock would make
the root different on every build of the same sources, and it is exactly
that byte-for-byte reproducibility which made the unlabelled root
identifiable in the first place; `sources` is the newest component commit
date instead. `state` says `modified` when a component was built from a
tree with uncommitted changes, which is the one thing that makes a commit
a lie.

Only what is in the root is listed. The kernel and U-Boot are on the boot
partition and say what they are themselves - `/proc/version` carries the
kernel's git describe, and U-Boot prints its version at every start.
`STAMP=` empty leaves the file out.

## Starting things on the box

The root is read only and smolsh has no `&`, so nothing starts a background
program except init - or `keeper`, which is in the root and does exactly
that:

```
su
keeper /bin/smolbus_broker
keeper /bin/smolwebui_server                       # port 8080
keeper /bin/smolwebui_console <broker> MVME147=<topic>
```

Serial bridges are not started like this any more: the image runs
smolmqtt's `bridged`, which reports the box's USB-serial adapters and starts
a `serial2mqtt` on one when asked (`bridgectl <broker> up <box> usb:3-1
<topic> <baud> [pace_ms]`; see smolmqtt's README). Nothing is bridged at
boot, so after a reboot the bridges are asked for again.

The smolwebui_console line puts bridged consoles onto the box's web page,
with a keyboard: it subscribes to the `<topic>/rx` the bridge beside it
publishes and sends keystrokes back as `<topic>/tx`, so the page and
`clank` are looking at the same bytes through the same path and neither
has to know about the other. **Input starts locked** and there is a
toggle on the page to unlock it, which is what keeps a browser tab from
typing at a board mid-transfer.

To start one at boot put it in `rdargs` in `u-boot.env` as a minion, with
commas where the spaces would be, since the environment cannot carry quotes:

```
smolinit.minion=/bin/beacon,192.168.2.1,landisk
```

`BEACON_BROKER` in `config.mk` does exactly that for smolmqtt's beacon.

## Where things are

```
Makefile              the build; one rule builds either board's image
config.mk.example     every knob, with why it exists
tools/mkcard.py       assembles and then verifies a card image
ci/config.mk          the configuration the CI workflow builds with
.github/workflows/    builds both images on a runner from scratch
```
