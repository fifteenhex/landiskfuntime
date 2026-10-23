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
| U-Boot defconfig | `landisk_defconfig` | `landisk_usl5p_defconfig` |

They are otherwise the same box - same CPLD, same console on SCIF1, same RTC
behind SCIF0's port pins - and they run the same kernel.

## What you need

A `sh4` cross compiler that can build the kernel and link static nolibc
binaries (Debian's `gcc-sh4-linux-gnu` will do), and on the host:
`e2fsprogs` (`mke2fs`, `e2fsck`, `debugfs`), `erofs-utils` (`mkfs.erofs`),
`gzip`, `python3`.

Three trees, by default checkouts beside this one:

* **`../u-boot`** - with the LANDISK port: the SPL carrying the boot stub the
  ROM jumps to, `landisk_defconfig` and `landisk_usl5p_defconfig`. The USL-5P
  needs the `ide` driver's devicetree binding as well, without which U-Boot
  binds no IDE device at all and never sees the CompactFlash.
* **`../linux`** - with `landisk_defconfig`. One kernel serves both boards:
  the LANDISK is a legacy SH board with no devicetree to match a model to, and
  the defconfig has both the PCI IDE controller and the CF window in it.
* **`../smolutils`** - the root filesystem, built here rather than taken as a
  file somebody made earlier. Its build also wants `../nolibc-extensions` and
  `../tarwak`.

`make fetch` will clone or update the three for you; a tree that is already
there is fetched but never moved, since it may have your work in it.

## Building

```
cp config.mk.example config.mk
$EDITOR config.mk
make check          # toolchain, trees and host tools, before anything slow
make world          # kernel, both U-Boots, both images
```

After that `make` on its own reassembles the images from what is already
built, which takes seconds. `make help` lists the rest.

The kernel build is well over a gigabyte, and it goes under `$(O)` along with
everything else, so put `O` somewhere with room.

### The one thing you must set

The USL-5P's image is written to a CompactFlash card and has to end exactly at
its last sector, so it is built to a size rather than trimmed to one. Ask the
card:

```
blockdev --getsz /dev/sdX            # 512-byte sectors
```

and put that in `CARD_SECTORS_usl5p`. The default, 125184, is the 64 MB card a
stock USL-5P ships with.

## What is on an image

The layout is not ours to choose. SH-IPL+g, the ROM monitor in the board's
flash, reads LBA 0 of the disk it booted from into RAM at 0x8c200000 and jumps
there with nothing passed. So sector 0 is both code and partition table.

```
 LBA        byte
 0 ─────── 0x000000 ┬───────────────────────────────────────────────┐
                    │ MBR: the SPL's boot sector stub               │ ← the ROM
                    │   @0x1be  partition table (64 bytes)          │   reads THIS
                    │   @0x1fe  0x55 0xaa                           │   and jumps
 1 ─────── 0x000200 ┼───────────────────────────────────────────────┤
                    │ the rest of u-boot-spl.bin  (~15 KiB)         │
                    │   ext4 reader + DOS partition table +         │
                    │   the ROM's READ SECTORS service              │
 128 ───── 0x010000 ┼───────────────────────────────────────────────┤ ← the stub
                    │ unused gap                                    │   stops here
 2048 ──── 0x100000 ┼═══════════════════════════════════════════════╡
                    ║ partition 1 - type 0x83, bootable, ext4       ║
                    ║   /u-boot.img     ← the SPL finds this BY NAME║
                    ║   /u-boot.env     imported at every start     ║
                    ║   /boot/zImage    }  what bootcmd loads       ║
                    ║   /boot/initrd.gz }                           ║
                    ╜                                               ╜
```

Nothing above is at a fixed offset except the SPL itself: it has ext4 and the
partition table linked into it and looks `u-boot.img` up by name, so the file
can be replaced in place by anything that can write the filesystem - U-Boot's
own `ext4write`, or `cp` from Linux on the box.

The boot chain, and what each step is allowed to assume:

| step | finds its payload by | fixed? |
|---|---|---|
| SH-IPL+g ROM → boot stub | LBA 0, hardwired in the ROM | yes, unavoidable |
| boot stub → SPL | LBA 1..127 | yes, but self-contained |
| SPL → `u-boot.img` | partition table, then ext4 by filename | no |
| U-Boot → `u-boot.env`, kernel, initrd | ext4 by filename | no |

The root is an erofs, loaded as a classic initrd and unpacked into `/dev/ram0`.
Nothing on the disk has to exist beyond the boot partition for the box to come
up, which is why one image per board is enough.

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

## Where things are

```
Makefile              the build; one rule builds either board's image
config.mk.example     every knob, with why it exists
tools/mkcard.py       assembles and then verifies a card image
ci/config.mk          the configuration the CI workflow builds with
.github/workflows/    builds both images on a runner from scratch
```
