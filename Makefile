# SPDX-License-Identifier: GPL-2.0
#
# landiskfuntime: bootable disk images for the I-O DATA LANDISK boxes, built
# from mainline-ish U-Boot, a mainline-ish kernel and smolutils. Two boards,
# one image each:
#
#   hdl     the HDL series (SH7751R, disk on an Artop IDE controller on PCI).
#           The image is the front of a disk: SPL, then a 64 MiB boot
#           partition. Whatever the disk holds behind that is yours.
#   usl5p   the USL-5P (same board, no PCI IDE; it boots from the
#           CompactFlash socket on area 5). The image is sized to the card,
#           so it has to be told how big the card is.
#
# Both boot the same way and to the same place: ROM -> SPL -> U-Boot -> kernel
# with an erofs initrd, up to a shell on the serial console. See README.md.
#
# Copy config.mk.example to config.mk and set the toolchain, then `make
# import` for the trees landiskfuntime.repos pins; `make world` then builds
# everything, and `make` on its own assembles the images out of what is
# already built.

-include config.mk

O ?= out

# ---------------------------------------------------------------------- boxes
# A box is one physical board: which board it is, what it runs at boot, which
# broker it talks to. config.mk says where things are on the machine that
# builds; boxes/<name>.mk says what goes on one box's card, and is committed,
# so that a card can be rebuilt from this repository alone.
#
#   make BOX=usl5p                  the image every USL-5P runs, in $(O)/usl5p/
#
# What only that box has - its environment, its root, its image - is built in
# BOXO, a directory of its own, so that two boxes never share a file whose
# content differs between them (make would not notice the switch). What every
# box of a board shares - the kernel, U-Boot, the component tarballs - stays
# in O.
BOX ?=
ifneq ($(strip $(BOX)),)
ifeq ($(wildcard boxes/$(BOX).mk),)
$(error BOX=$(BOX): there is no boxes/$(BOX).mk; see boxes/README)
endif
include boxes/$(BOX).mk
BOXO := $(O)/$(BOX)
else
BOXO := $(O)
endif
J ?= $(shell nproc)

# V=1 to see the commands rather than one line per thing built.
ifeq ($(V),1)
Q =
else
Q = @
endif

BOARDS = hdl usl5p

# A change to config.mk changes what goes into an image - which kernel, which
# root, what the environment says - without changing any file in it, so the
# images have to depend on it. Same for this Makefile, which is where the
# defaults live.
CONFIG_MK = $(wildcard config.mk) Makefile $(if $(BOX),boxes/$(BOX).mk)

# ------------------------------------------------------------ reproducibility
# Everything that would otherwise put the time of the build into an image:
# U-Boot's version string, smold's "smolutils init (<date>)", the kernel's
# version, the FAT boot partition's timestamps. All take it from here, so the
# same pins make the same bytes. It is the date of the last commit to move a
# pin, which is the date the sources became what they are; set it in the
# environment to override.
ifeq ($(origin SOURCE_DATE_EPOCH),undefined)
SOURCE_DATE_EPOCH := $(shell git log -1 --format=%ct -- landiskfuntime.repos 2>/dev/null)
endif
export SOURCE_DATE_EPOCH

# The kernel ignores SOURCE_DATE_EPOCH for its own version string, which it
# takes verbatim from this, and stamps the build user and host into it too.
KBUILD_BUILD_TIMESTAMP ?= $(shell LC_ALL=C date -u -d @$(SOURCE_DATE_EPOCH) 2>/dev/null)
KBUILD_BUILD_USER      ?= landiskfuntime
KBUILD_BUILD_HOST      ?= landiskfuntime
# The "#1" in uname -v: a fresh tree has no counter and prints "#" alone, and a
# reused one counts its own builds.
KBUILD_BUILD_VERSION   ?= 1
export KBUILD_BUILD_TIMESTAMP KBUILD_BUILD_USER KBUILD_BUILD_HOST KBUILD_BUILD_VERSION

# ---------------------------------------------------------------- toolchain
# The compiler is part of what a card is built from, so it is pinned like the
# sources: kernel.org's crosstool build of GCC and binutils with no libc,
# which is all the kernel, U-Boot and nolibc need, fetched by `make toolchain`
# and checked against TOOLCHAIN_SHA256. The tarball is kept in TOOLCHAIN_DIR,
# so `make toolchain-verify` can say whether an installed compiler is still
# byte for byte what it unpacked.
#
# TOOLCHAIN_SHA256 is the sha256 of the tarball this repository's cards have
# been built with (16.2.0, as unpacked on the build VM). It has not yet been
# compared with kernel.org's signed list,
#   https://mirrors.edge.kernel.org/pub/tools/crosstool/files/bin/x86_64/16.2.0/sha256sums.asc
# which is the thing to do when bumping it.
TOOLCHAIN_VER    ?= 16.2.0
TOOLCHAIN_TARGET ?= sh4-linux
TOOLCHAIN_HOST   ?= x86_64
TOOLCHAIN_SHA256 ?= 269bb001ec11eaceab1cef3ee1280eef4339679ea1353558939a51305d141de7
TOOLCHAIN_DIR    ?= toolchain
TOOLCHAIN_TAR     = $(TOOLCHAIN_HOST)-gcc-$(TOOLCHAIN_VER)-nolibc-$(TOOLCHAIN_TARGET).tar.gz
TOOLCHAIN_URL     = https://mirrors.edge.kernel.org/pub/tools/crosstool/files/bin/$(TOOLCHAIN_HOST)/$(TOOLCHAIN_VER)/$(TOOLCHAIN_TAR)
TOOLCHAIN_ROOT    = $(abspath $(TOOLCHAIN_DIR))/gcc-$(TOOLCHAIN_VER)-nolibc/$(TOOLCHAIN_TARGET)

# Point it somewhere else in config.mk and `make check` still insists on the
# pinned version and target; only `make toolchain-verify` can say it is the
# same build.
CROSS_COMPILE ?= $(TOOLCHAIN_ROOT)/bin/$(TOOLCHAIN_TARGET)-

# ------------------------------------------------------------------- pieces
# Checkouts, by default under ./src where `make import` puts them, at the
# commits landiskfuntime.repos pins. Point any of them at a tree of your own
# in config.mk; `make pins` (run by `make check`, so by every build) says
# whether that tree is on its pin.
SRC ?= src
UBOOT_SRC     ?= $(SRC)/u-boot
KERNEL_SRC    ?= $(SRC)/linux
SMOLUTILS_DIR ?= $(SRC)/smolutils

# smolutils' build wants these. Both come out of the kernel's repository by
# git archive, at their pins, so the root needs no kernel checkout and no
# kernel build: the UAPI headers at the kernel's own pin, and nolibc at
# landiskfuntime.repos' separate nolibc pin. Set either in config.mk to use
# something else; the build then says it is not using the pinned one.
UAPIDIR      ?= $(O)/uapi/include
NOLIBCDIR    ?= $(O)/nolibc
NOLIBCEXTDIR ?= $(SRC)/nolibc-extensions
# tarwak lays the rootfs out; smolutils' build errors without it. Built in
# its own tree with meson if it is not there.
TARWAK_DIR   ?= $(SRC)/tarwak
TARWAK       ?= $(TARWAK_DIR)/build/tarwak

# ------------------------------------------------------------------- kernel
# One kernel for both boards: the LANDISK is a legacy SH board, so there is no
# device tree to match to a model, and the CF window and the PCI IDE
# controller are both in landisk_defconfig.
#
# Built from the kernel pin and nothing else: the pinned commit is exported
# from KERNEL_SRC's repository with git archive into KERNEL_TREE and built out
# of tree in KERNEL_OUT, so KERNEL_SRC can be an objects-only clone, and
# whatever its checkout says (another branch, local edits) cannot get in.
# The zImage is then copied to $(O)/zImage, which is what goes on a card; the
# tree and the objects can be thrown away, and on a machine short of disk both
# belong somewhere temporary (config.mk).
KDEFCONFIG  ?= landisk_defconfig
KERNEL_TREE ?= $(abspath $(O))/linux-src
KERNEL_OUT  ?= $(abspath $(O))/kernel
ZIMAGE      ?= $(abspath $(O))/zImage

# Of every other architecture and of these subtrees the export takes only the
# Kconfig, Makefile* and Kbuild files and the syscall tables (*.tbl, which
# scripts/checksyscalls compares against x86's; fs/hostfs includes
# arch/um/scripts/Makefile.rules), which
# the configuration reads even when nothing in them is built (Kconfig follows
# a `source` inside an `if ARM` all the same; crypto/Kconfig does that for
# every architecture). They are
# 800 MB of a 1450 MB tree and landisk_defconfig builds nothing in any of
# them. If a configuration ever does, the build stops on a missing source
# file; it cannot quietly build something different.
KERNEL_STUB_DIRS ?= Documentation drivers/gpu drivers/media drivers/accel \
	drivers/infiniband drivers/iio drivers/staging sound/soc sound/pci \
	tools/perf tools/testing

# The version a kernel reports, uname -r: 7.3.0-g<12 digits of the pin>, as a
# kernel built in a git checkout says. An exported tree has no git for
# setlocalversion to ask, so it is given here.
KERNEL_LOCALVERSION ?= -g$(shell $(REPOS) version linux | cut -c1-12)

KERNEL_MAKE = $(MAKE) -C $(KERNEL_TREE) ARCH=sh O=$(KERNEL_OUT) \
	CROSS_COMPILE=$(CROSS_COMPILE) LOCALVERSION=$(KERNEL_LOCALVERSION)

# ------------------------------------------------------------------- U-Boot
# Per board, because the two differ in where the disk is: the defconfigs carry
# the ATA window (base, stride, register offsets) and the USL-5P's devicetree
# with the CF node in it. Out of tree, one directory per board.
UBOOT_DEFCONFIG_hdl   ?= landisk_defconfig
UBOOT_DEFCONFIG_usl5p ?= landisk_usl5p_defconfig

uboot_out  = $(abspath $(O))/uboot-$(1)
UBOOT_IMG   = $(O)/uboot-$(1)/u-boot.img
UBOOT_SPL   = $(O)/uboot-$(1)/spl/u-boot-spl.bin

# ------------------------------------------------------------------- smolutils
# The root, as an erofs the kernel takes as a classic initrd: it is unpacked
# into /dev/ram0 and that is the root, so no disk partition has to exist for a
# box to boot to a shell. Which is what makes one image enough per board.
SMOL_CPU ?= sh4
SMOLUTILS_TAR = $(SMOLUTILS_DIR)/sh-$(SMOL_CPU).tar

# What mkfs.erofs is told, kept the same as smolutils' own EROFS_CMD so that a
# root built here is the one that tree would have built.
EROFS_OPTS ?= -E force-inode-compact,all-fragments,dedupe -zlz4hc

# More programs for the root, as <path on the root>=<file here>. The root is
# read only and there is no package manager, so this is the only way anything
# gets onto a box: a bridge for the USB serial converters it hosts, a driver's
# firmware, a program being worked on. Everything under /bin or /sbin is
# installed executable, anything else read only.
#
# It goes in by appending to the tar smolutils' own build produces - tarwak
# has already put the ownership and the capabilities in there - rather than by
# unpacking and rebuilding the tree, which would need a privileged build to
# keep either.
ROOT_EXTRA ?=

ROOT_EXTRA_SRCS = $(foreach p,$(ROOT_EXTRA),$(word 2,$(subst =, ,$(p))))

SMOLUTILS_MAKE = $(MAKE) -C $(SMOLUTILS_DIR) -f Makefile.sh CPU=$(SMOL_CPU) \
	CROSS_COMPILE=$(CROSS_COMPILE) UAPIDIR=$(abspath $(UAPIDIR)) \
	NOLIBCDIR=$(abspath $(NOLIBCDIR)) NOLIBCEXTDIR=$(abspath $(NOLIBCEXTDIR)) \
	TARWAK=$(abspath $(TARWAK))

# ---------------------------------------------------------------- smolwebui
# A web interface for the box, and the bus it talks over. smolbus_broker
# carries the messages, smolwebui_server serves the page and talks HTTP to a
# browser, and any program that wants a page registers its widgets with the
# broker - which on this box means whatever ends up driving the USB serial
# converters it hosts.
#
# Both come from checkouts under SRC and go into the root as the tarwak
# tarballs their own builds produce, so the paths and modes are theirs rather
# than something guessed here. Set SMOLWEBUI_DIR empty for a card without it.
SMOLWEBUI_DIR ?= $(SRC)/smolwebui
SMOLBUS_DIR   ?= $(SRC)/smolbus

# smolmqtt: the MQTT client and the little bridges over it. serial2mqtt is why
# this is not optional on the USL-5P - that box hosts the serial consoles of
# the other boards on the bench (an MVME147 and a T-SH7706LSR, on USB
# converters) and relays them to the broker, so a root without it leaves those
# two with no console at all. mqttfile is how files reach any of them.
#
# Learned the hard way: a root built from smolutils alone boots perfectly and
# takes the rest of the bench off the air.
#
# It is no longer separable from SMOLWEBUI_DIR either: smolwebui_console, which
# puts those same consoles on the web page, is built against smolmqtt.
SMOLMQTT_DIR  ?= $(SRC)/smolmqtt

# nanopb, for smolmqtt's bridged (the serial bridge provider) and bridgectl:
# their messages are protobuf. Only its C runtime is compiled in; the
# generated bridge.pb.[ch] are committed in smolmqtt, so no protoc here.
NANOPB_DIR    ?= $(SRC)/nanopb

# How every smol* project here is built: one arch, one toolchain, and paths to
# the siblings. NOPIE because upstream nolibc cannot self-relocate yet.
SMOL_MAKE = $(MAKE) SMOL_ARCH=$(SMOL_CPU) NOPIE=1 \
	CROSS_COMPILE=$(CROSS_COMPILE) UAPIDIR=$(abspath $(UAPIDIR)) \
	NOLIBCDIR=$(abspath $(NOLIBCDIR)) \
	NOLIBCEXTDIR=$(abspath $(NOLIBCEXTDIR)) \
	SMOLUTILSDIR=$(abspath $(SMOLUTILS_DIR)) TARWAK=$(abspath $(TARWAK)) \
	NANOPBDIR=$(abspath $(NANOPB_DIR))

ifneq ($(strip $(SMOLWEBUI_DIR)),)
ROOT_TARS += $(O)/smolbus.$(SMOL_CPU).tar $(O)/smolwebui.$(SMOL_CPU).tar
endif

ifneq ($(strip $(SMOLMQTT_DIR)),)
ROOT_TARS += $(O)/smolmqtt.$(SMOL_CPU).tar
endif

.PHONY: smolwebui
smolwebui: check nolibc uapi
	@[ -d "$(SMOLBUS_DIR)" ] || { \
		echo "no smolbus checkout at $(SMOLBUS_DIR); it carries the"; \
		echo "messages between the server and the programs with pages."; \
		exit 1; }
	@[ -d "$(SMOLMQTT_DIR)" ] || { \
		echo "no smolmqtt checkout at $(SMOLMQTT_DIR); smolwebui_console"; \
		echo "is built against it, so smolwebui needs it even on a card"; \
		echo "that would otherwise do without MQTT."; exit 1; }
	$(SMOL_MAKE) -C $(SMOLBUS_DIR) smolbus.$(SMOL_CPU).tar
	$(SMOL_MAKE) -C $(SMOLWEBUI_DIR) \
		SMOLBUSDIR=$(abspath $(SMOLBUS_DIR)) \
		SMOLMQTTDIR=$(abspath $(SMOLMQTT_DIR)) \
		smolwebui.$(SMOL_CPU).tar

.PHONY: smolmqtt
smolmqtt: check nolibc uapi
	@[ -d "$(SMOLMQTT_DIR)" ] || { \
		echo "no smolmqtt checkout at $(SMOLMQTT_DIR); serial2mqtt is in"; \
		echo "it, and the USL-5P carries the other boards' consoles."; \
		echo "set SMOLMQTT_DIR empty for a card without it."; exit 1; }
	$(SMOL_MAKE) -C $(SMOLMQTT_DIR) smolmqtt.$(SMOL_CPU).tar

# A copy of each tarball, for the same reason the root's own copy exists: both
# targets are phony and re-tar every time, and a tar records an mtime per
# member, so depending on them directly would rebuild the root and both images
# on every run. Restage only when a binary is actually newer.
define smol_tar_rule
$(O)/$(1).$(SMOL_CPU).tar: $(3) | $(O)
	@if [ ! -f $$@ ] || [ -n "$$$$(find $(2) -maxdepth 1 \
		-name '*.$(SMOL_CPU).elf' -newer $$@ -print -quit)" ]; then \
		printf '  root:    %s from %s\n' $$@ $(2)/$(1).$(SMOL_CPU).tar; \
		cp $(2)/$(1).$(SMOL_CPU).tar $$@; \
	fi
endef
$(eval $(call smol_tar_rule,smolbus,$(SMOLBUS_DIR),smolwebui))
$(eval $(call smol_tar_rule,smolwebui,$(SMOLWEBUI_DIR),smolwebui))
$(eval $(call smol_tar_rule,smolmqtt,$(SMOLMQTT_DIR),smolmqtt))

# ------------------------------------------------------------------- layout
# What the partition table says, per board, as --part <type>,<size>[,<source>]
# in table order. Partition 1 is the one the SPL reads u-boot.img out of and
# U-Boot loads the kernel from, so it is also where BOOT_FILES go.
#
# The HDL's image is the front of a hard disk and says nothing about the rest
# of it: one ext4 partition, and the image ends with it. Root and data
# partitions go behind it afterwards with fdisk.
PART_MB_hdl   ?= 64
PARTS_hdl     ?= ext4,$(PART_MB_hdl)M
BOOT_FILES_hdl = u-boot.env=$(BOXO)/u-boot-hdl.env \
		 boot/zImage=$(ZIMAGE) \
		 boot/initrd.gz=$(BOXO)/initrd.gz
BOOT_DEPS_hdl  = $(BOXO)/initrd.gz
CARD_ARGS_hdl ?=

# The USL-5P's image ends with its last partition, about 34 MB, so the same
# image fits any card a USL-5P has: the stock 64 MB one and the 254 MB one in
# the second box alike. Writing it leaves the rest of the card as it was,
# which nothing reads. CARD_SECTORS_usl5p pads the image to a whole card
# (`blockdev --getsz /dev/sdX`) for anybody who wants the tail zeroed too; it
# is not a property of the build and no box file sets it.
#
# Its layout is A/B: a FAT partition with U-Boot, its environment and the
# kernel on it - FAT because anything can write one, including the SPL, which
# is smaller for reading FAT than ext4 - and then two root partitions, each
# holding a read-only erofs image written to the partition raw. An update is
# written into whichever one is not running, and ${rootdev} in u-boot.env says
# which that is. The rest of the card is left unallocated: it is the owner's,
# and a partition table that claims it would have to be rewritten to use it.
CARD_SECTORS_usl5p ?=
FAT_MB_usl5p       ?= 16
ROOT_MB_usl5p      ?= 8
PARTS_usl5p        ?= fat16,$(FAT_MB_usl5p)M \
		      raw,$(ROOT_MB_usl5p)M,$(BOXO)/rootfs.erofs \
		      raw,$(ROOT_MB_usl5p)M,$(BOXO)/rootfs.erofs
BOOT_FILES_usl5p    = u-boot.env=$(BOXO)/u-boot-usl5p.env \
		      boot/zImage=$(ZIMAGE)
BOOT_DEPS_usl5p     = $(BOXO)/rootfs.erofs
CARD_ARGS_usl5p    ?= $(if $(CARD_SECTORS_usl5p),--card-sectors $(CARD_SECTORS_usl5p))

# Partition 1 may not start below LBA 128 - that is inside the sectors the
# SPL's boot stub reads. 2048 is the modern default and leaves room to spare.
PART_START ?= 2048

# ------------------------------------------------- what the environment says
# U-Boot reads /u-boot.env off the boot partition at every start, so these are
# per card rather than compiled in. root= only matters for a box booted off a
# disk partition - the images here boot the initrd and never use it - but it is
# what the built-in `bootz` path would use, so each board gets the one that
# matches how its disk is laid out.
# The HDL's root is a partition somebody adds behind the boot one; the
# USL-5P's is partition 2 or 3, each a read-only erofs written to the
# partition raw. Switching a USL-5P to its other root is one line in
# /u-boot.env on the card, or `setenv rootdev /dev/sda3; saveenv`-less
# editing of that file from the running system.
ROOTDEV_hdl   ?= /dev/sda3
ROOTDEV_usl5p ?= /dev/sda2
ROOTARGS_hdl   ?= rw
ROOTARGS_usl5p ?= ro rootfstype=erofs rootwait

# One line about rootdev in the generated file, since what it means differs:
# on the HDL it is a partition somebody has yet to make.
ENV_NOTE_hdl   ?= rootdev is the partition to mount as root, which on this \
		  board is one you add behind the boot partition with fdisk.
ENV_NOTE_usl5p ?= rootdev picks which of this card's two erofs root \
		  partitions to boot; an update is written into the other one, \
		  and changing this line is how the box is switched over.
HOSTNAME_hdl   ?= landisk
HOSTNAME_usl5p ?= usl5p

# A board of which there is more than one on the bench names itself instead:
# <prefix>-<the last three bytes of its MAC>, e.g. usl5p-650d8d, so one image
# serves every USL-5P and no two of them share a beacon. The MAC is the
# RTL8139's, from the EEPROM I-O DATA programmed (the SoC has no unique ID and
# the stock firmware keeps no serial number; the MAC is what it shows too).
#
# U-Boot works it out at boot. It does not expand a variable inside another
# variable's value, so the environment carries @HOST@ wherever the name goes
# and setargs replaces it, with setexpr, before composing the command line.
# Empty for a fixed name from HOSTNAME_<board>.
HOSTNAME_MAC_hdl   ?=
HOSTNAME_MAC_usl5p ?= usl5p
host_of     = $(if $(HOSTNAME_MAC_$(1)),@HOST@,$(HOSTNAME_$(1)))
host_longest = $(if $(HOSTNAME_MAC_$(1)),$(HOSTNAME_MAC_$(1))-000000,$(HOSTNAME_$(1)))

# The console both the ROM and U-Boot use. 9600 is not a choice: it is what the
# ROM talks at, and the kernel inherits it so that one terminal sees the whole
# boot.
CONSOLE ?= ttySC1,9600
CONSOLE_DEV = /dev/$(firstword $(subst $(comma), ,$(CONSOLE)))
comma = ,

# smolinit arguments, after the "--" the kernel command line needs. securetty
# makes the serial console a secure one, which is what gets you a root shell on
# a box with no other way in; drop it for anything that is not a bench.
RDARGS ?= smolinit.getty=$(CONSOLE_DEV) smolinit.hostname=$(1) \
	  smolinit.dhcpif=eth0 \
	  $(if $(SECURETTY),smolinit.securetty=$(CONSOLE_DEV)) \
	  $(if $(TELNETD),smolinit.minion=/sbin/telnetd) \
	  $(if $(BEACON_BROKER),smolinit.minion=/bin/beacon$(comma)$(BEACON_BROKER)$(comma)$(or $(BEACON_TOPIC),$(1)/beacon)) \
	  $(if $(SMOLWEBUI_DIR),$(WEBUI_MINIONS)) \
	  $(foreach m,$(MINIONS),smolinit.minion=$(m))

# A login over the network, which is how you get in when the serial console is
# busy carrying somebody else's. Every other box on this bench runs one.
#
# It goes with SECURETTY, and the two are worth setting together: with a
# secure tty, telnetd prints a one-off code there and admits nobody without
# it, which is right in front of the board and useless when the only thing
# reading that console is a one-way bridge. Both cost command line characters,
# which on a board that is already carrying somebody else's consoles is the
# thing in short supply - see CMDLINE_MAX.
TELNETD   ?= y
SECURETTY ?= y

# Anything else this particular board should start at boot, one entry per
# program, as smold wants it: the program then its arguments with commas where
# the spaces would be, since u-boot.env cannot carry quotes.
#
# This is where the USL-5P's real job goes. It hosts the serial consoles of the
# boards that have no network of their own - an MVME147 on an FT232R, a
# T-SH7706LSR on a PL2303 - and bridges them to MQTT with serial2mqtt. Those
# bridges used to be started by hand into /tmp, so every reboot of this box
# took the rest of the bench off the air until somebody noticed. As minions
# they come back by themselves.
#
# They are not defaulted here: the device names depend on which converter
# enumerated first and the broker address is not this repository's business.
# See config.mk.example.
#
# smold keeps eight minion slots and allows sixteen arguments each, and
# telnetd, the beacon and the three web interface ones are five of the eight
# before this list is read. Two serial2mqtt bridges and a smolwebui_console
# are the other three, so this box is at the limit. A ninth is refused with
# "Too many minions" on the console, which at 9600 baud goes past in the boot.
MINIONS ?=

# The web interface, started at boot when SMOLWEBUI_DIR put it in the root.
# Having the binaries there is not enough - smold starts nothing it was not
# told to - so without these the server is on the card and never runs, which
# is exactly how it looked for a while.
#
# In this order, and it matters: the broker has to be listening before the two
# that talk to it. They tolerate it not being up yet, but only since smolbus
# `intern-registry-race-20261025` and smolwebui `intern-sysinfo-brokerwait-20261025`
# - before those, losing that race cost the whole boot in silence.
WEBUI_MINIONS ?= smolinit.minion=/bin/smolbus_broker \
		 smolinit.minion=/bin/smolwebui_server \
		 smolinit.minion=/bin/smolwebui_sysinfo

# smolmqtt's beacon says "I am here" on MQTT once a minute, under
# <BEACON_TOPIC>/<hostname>. Set BEACON_BROKER to start it at boot. The
# arguments are comma separated because u-boot.env can't carry quotes.
#
# BEACON_TOPIC defaults to <hostname>/beacon, which is what the rest of this
# bench looks like: usl5p/beacon beside usl5p/serial. It is published to
# verbatim - smolmqtt's beacon stopped appending the host's name once it was
# clear that a family name like "landisk" put one board's beacon inside
# another's tree, and the name is in the document anyway.
BEACON_BROKER ?=
BEACON_TOPIC  ?=

# More files for the boot partition, as <path on the card>=<file here>. Kernel
# modules, a second kernel to fall back on, anything U-Boot should be able to
# load by name.
BOOT_EXTRA ?=

FORCE:

# ---------------------------------------------------------------- the targets
.PHONY: all cards world $(BOARDS) kernel uboot \
	smolutils check import update lock public pins nolibc uapi release repro-check \
	toolchain toolchain-verify qemu-check host-info \
	clean help

all: cards

cards: $(if $(BOX),$(BOXO)/$(BOX_BOARD).img,$(foreach b,$(BOARDS),$(BOXO)/$(b).img))

hdl:   $(BOXO)/hdl.img
usl5p: $(BOXO)/usl5p.img

# Everything, in the order the pieces need. Recursive rather than a list of
# prerequisites so that -j does not start a kernel build and a U-Boot build in
# the same tree at the same time.
world:
	$(MAKE) kernel
	$(MAKE) uboot
	$(MAKE) cards

# --------------------------------------------------------------------- deps
REQUIRED = CROSS_COMPILE UBOOT_SRC KERNEL_SRC SMOLUTILS_DIR
MISSING := $(strip $(foreach v,$(REQUIRED),$(if $($(v)),,$(v))))

check:
	@if [ -n "$(MISSING)" ]; then \
		echo "landiskfuntime: not configured; missing: $(MISSING)"; \
		echo "copy config.mk.example to config.mk and fill it in"; \
		exit 1; fi
	@command -v $(CROSS_COMPILE)gcc >/dev/null || { \
		echo "landiskfuntime: no $(CROSS_COMPILE)gcc; \`make toolchain\`"; exit 1; }
	@v=$$($(CROSS_COMPILE)gcc -dumpversion) t=$$($(CROSS_COMPILE)gcc -dumpmachine); \
	[ "$$v" = "$(TOOLCHAIN_VER)" ] && [ "$$t" = "$(TOOLCHAIN_TARGET)" ] || { \
		echo "landiskfuntime: $(CROSS_COMPILE)gcc is $$v for $$t, and the pinned"; \
		echo "  toolchain is $(TOOLCHAIN_VER) for $(TOOLCHAIN_TARGET); \`make toolchain\`"; exit 1; }
	@for t in mke2fs e2fsck debugfs mkfs.erofs; do \
		command -v $$t >/dev/null || PATH=$$PATH:/sbin:/usr/sbin command -v $$t >/dev/null || { \
			echo "landiskfuntime: $$t is not installed"; exit 1; }; done
	$(Q)$(MAKE) --no-print-directory pins
	@echo "  ok:      toolchain $(CROSS_COMPILE)gcc, trees and host tools are there"

toolchain:
	$(Q)mkdir -p $(TOOLCHAIN_DIR)
	$(Q)if [ ! -f $(TOOLCHAIN_DIR)/$(TOOLCHAIN_TAR) ]; then \
		echo "  fetch:   $(TOOLCHAIN_URL)"; \
		curl -fL --retry 3 -o $(TOOLCHAIN_DIR)/$(TOOLCHAIN_TAR).tmp $(TOOLCHAIN_URL) && \
		mv $(TOOLCHAIN_DIR)/$(TOOLCHAIN_TAR).tmp $(TOOLCHAIN_DIR)/$(TOOLCHAIN_TAR) || exit 1; \
	fi
	$(Q)echo "$(TOOLCHAIN_SHA256)  $(TOOLCHAIN_DIR)/$(TOOLCHAIN_TAR)" | sha256sum -c --quiet - || { \
		echo "$(TOOLCHAIN_TAR) is not the pinned toolchain"; exit 1; }
	$(Q)[ -x $(TOOLCHAIN_ROOT)/bin/$(TOOLCHAIN_TARGET)-gcc ] || \
		tar -C $(TOOLCHAIN_DIR) -xzf $(TOOLCHAIN_DIR)/$(TOOLCHAIN_TAR)
	@echo "  ok:      toolchain $(TOOLCHAIN_ROOT)"

# What the compiler is made of, compared with the pinned tarball member by
# member. Hard links come out of tar -O empty and are skipped.
TOOLCHAIN_VERIFY = bin/$(TOOLCHAIN_TARGET)-gcc bin/$(TOOLCHAIN_TARGET)-as \
	bin/$(TOOLCHAIN_TARGET)-objcopy libexec/gcc/$(TOOLCHAIN_TARGET)/$(TOOLCHAIN_VER)/cc1 \
	libexec/gcc/$(TOOLCHAIN_TARGET)/$(TOOLCHAIN_VER)/lto1
toolchain-verify:
	$(Q)echo "$(TOOLCHAIN_SHA256)  $(TOOLCHAIN_DIR)/$(TOOLCHAIN_TAR)" | sha256sum -c --quiet - || exit 1
	$(Q)root=$$(dirname $$(dirname $(CROSS_COMPILE)gcc)); bad=0; \
	for f in $(TOOLCHAIN_VERIFY); do \
		a=$$(tar -xOzf $(TOOLCHAIN_DIR)/$(TOOLCHAIN_TAR) gcc-$(TOOLCHAIN_VER)-nolibc/$(TOOLCHAIN_TARGET)/$$f | sha256sum | cut -d' ' -f1); \
		b=$$(sha256sum < $$root/$$f | cut -d' ' -f1); \
		if [ "$$a" = "$$b" ]; then echo "  same:    $$f"; else echo "  DIFFERS: $$f"; bad=1; fi; \
	done; exit $$bad

# ------------------------------------------------------------------- sources
# landiskfuntime.repos says what every image is built from; tools/repos.py
# reads it. See the top of that file for what a pin is and when to move one.
#
# REPOS_BASE replaces ssh://gitolite3@192.168.3.2 at the front of every URL in it.
# LINUX_REFERENCE is an existing linux repository to borrow objects from, so
# the clone is not gigabytes. LINUX_CHECKOUT=no clones the kernel's objects
# without checking a tree out, which is all the root needs (nolibc and the
# UAPI headers come out by git archive); `make kernel` needs the checkout,
# and LINUX_CHECKOUT=yes makes one. Left empty, a new clone gets a tree and
# an objects-only one stays objects-only.
REPOS_BASE      ?=
LINUX_REFERENCE ?=
LINUX_CHECKOUT  ?=
REPOS = python3 -I tools/repos.py $(if $(REPOS_BASE),--base $(REPOS_BASE))

# Only ever touches trees under SRC, and only the ones the build will use: a
# tree config.mk points somewhere else is somebody's, checked by `make pins`
# but never moved, and is not cloned here either.
# IMPORT_SHALLOW=yes fetches each pinned commit without its history: for CI,
# where the kernel's history would be most of the time and all of the disk.
# Not into clones you work in (it cuts their history off at the pin).
IMPORT_SHALLOW ?=

import:
	$(REPOS) import --src $(SRC) \
		$(if $(filter yes,$(IMPORT_SHALLOW)),--shallow) \
		$(if $(LINUX_REFERENCE),--reference $(LINUX_REFERENCE)) \
		$(if $(filter no,$(LINUX_CHECKOUT)),--no-checkout linux) \
		$(if $(filter yes,$(LINUX_CHECKOUT)),--checkout linux) \
		$(TREES)

# The lock: landiskfuntime.lock holds the exact commit of every entry, and
# import, pins and everything built follow it. A branch in the manifest says
# what to track; the lock says which commit of it this repository builds.
#
#   make update   every tree under SRC to its manifest version (a branch's
#                 tip), then a new lock from them. Commit the lock.
#   make lock     a new lock from the trees the build uses, as they are.
update:
	$(REPOS) --ignore-lock import --src $(SRC) \
		$(if $(LINUX_REFERENCE),--reference $(LINUX_REFERENCE)) \
		$(if $(filter no,$(LINUX_CHECKOUT)),--no-checkout linux) \
		$(if $(filter yes,$(LINUX_CHECKOUT)),--checkout linux) \
		$(TREES)
	$(Q)$(MAKE) --no-print-directory lock

lock:
	$(Q)$(REPOS) lock $(TREES)

# Which locked commits a rebuild from public repositories alone would find:
# the goal is all of them. Asks GitHub, read-only.
public:
	$(Q)$(REPOS) public

# Which tree the build takes each manifest entry from. import clones only the
# ones that are under SRC; pins checks all of them.
TREES = u-boot=$(UBOOT_SRC) linux=$(KERNEL_SRC) smolutils=$(SMOLUTILS_DIR) \
	smolbus=$(if $(SMOLWEBUI_DIR),$(SMOLBUS_DIR)) \
	smolwebui=$(SMOLWEBUI_DIR) smolmqtt=$(SMOLMQTT_DIR) \
	nanopb=$(if $(SMOLMQTT_DIR),$(NANOPB_DIR)) \
	nolibc-extensions=$(NOLIBCEXTDIR) tarwak=$(TARWAK_DIR)

# Every tree the build uses against its pin. A tree on the wrong commit, or
# with uncommitted changes, stops the build; PINS=warn lets it go on. A tree
# set empty in config.mk (SMOLWEBUI_DIR, SMOLMQTT_DIR) is not built and not
# checked. For the kernel only the commits are checked here, since the root
# needs nothing else of it; `make kernel` checks the tree.
PINS ?= strict
pins:
	$(Q)$(REPOS) pins $(if $(filter warn,$(PINS)),--warn) \
		$(filter-out linux=%,$(TREES)) --commit-only linux=$(KERNEL_SRC)

# nolibc and the UAPI headers, out of the kernel's repository at their pins.
# Each is redone only when its pin moves (the pin is written beside it), and
# neither is touched when config.mk points NOLIBCDIR or UAPIDIR elsewhere.
NOLIBC_OUT = $(abspath $(O))/nolibc
UAPI_OUT   = $(abspath $(O))/uapi

nolibc: | $(O)
	$(Q)if [ "$(abspath $(NOLIBCDIR))" != "$(NOLIBC_OUT)" ]; then \
		echo "  nolibc:  NOLIBCDIR=$(NOLIBCDIR), not the pinned nolibc"; \
	else \
		$(REPOS) nolibc --git $(KERNEL_SRC) --out $(NOLIBC_OUT); \
	fi

# headers_install needs the kernel's build machinery but none of its sources
# outside these paths: 74 MB out of the archive, against gigabytes for a
# checkout, and no compiler run.
UAPI_PATHS = Makefile Kbuild Kconfig scripts include arch/sh usr \
	tools/include tools/arch/sh

uapi: | $(O)
	$(Q)if [ "$(abspath $(UAPIDIR))" != "$(UAPI_OUT)/include" ]; then \
		echo "  uapi:    UAPIDIR=$(UAPIDIR), not the pinned kernel's headers"; \
		exit 0; \
	fi; \
	pin=$$($(REPOS) version linux) || exit 1; \
	[ "$$(cat $(UAPI_OUT)/.pin 2>/dev/null)" != "$$pin" ] || exit 0; \
	rm -rf $(O)/uapi-src $(O)/uapi-build $(UAPI_OUT) && \
	mkdir -p $(O)/uapi-src && \
	{ git -C $(KERNEL_SRC) archive $$pin $(UAPI_PATHS) | \
		tar -x -C $(O)/uapi-src; } && \
	$(MAKE) -s -C $(O)/uapi-src ARCH=sh CROSS_COMPILE=$(CROSS_COMPILE) \
		O=$(abspath $(O))/uapi-build INSTALL_HDR_PATH=$(UAPI_OUT) \
		headers_install && \
	echo $$pin > $(UAPI_OUT)/.pin && \
	rm -rf $(O)/uapi-src $(O)/uapi-build && \
	echo "  uapi:    $(UAPI_OUT) from linux $$(echo $$pin | cut -c1-12)"

# Built in its own tree, as its README says; only when TARWAK is the binary
# that build makes, since a TARWAK set to something else is not ours to build.
$(TARWAK_DIR)/build/tarwak:
	$(Q)[ -d $(TARWAK_DIR)/build ] || meson setup $(TARWAK_DIR)/build $(TARWAK_DIR) >/dev/null
	$(Q)meson compile -C $(TARWAK_DIR)/build >/dev/null
	@echo "  tarwak:  $@"

# ------------------------------------------------------------------- kernel
kernel: check
	$(Q)$(REPOS) pins --commit-only linux=$(KERNEL_SRC)
	$(Q)pin=$$($(REPOS) version linux) || exit 1; \
	if [ "$$(cat $(KERNEL_TREE)/.pin 2>/dev/null)" != "$$pin" ]; then \
		echo "  kernel:  exporting linux $$(echo $$pin | cut -c1-12) to $(KERNEL_TREE)"; \
		rm -rf $(KERNEL_TREE) $(KERNEL_OUT) && mkdir -p $(KERNEL_TREE) && \
		arches=$$(git -C $(KERNEL_SRC) ls-tree -d --name-only $$pin arch/ | \
			grep -v '^arch/sh$$') && \
		{ git -C $(KERNEL_SRC) archive $$pin -- . \
			$$(for d in $$arches $(KERNEL_STUB_DIRS); do echo ":!$$d"; done) | \
			tar -x -C $(KERNEL_TREE); } && \
		{ git -C $(KERNEL_SRC) ls-tree -r --name-only $$pin -- $$arches $(KERNEL_STUB_DIRS) | \
			grep -E '(^|/)(Kconfig[^/]*|Makefile[^/]*|Kbuild|[^/]*\.tbl)$$' | \
			xargs git -C $(KERNEL_SRC) archive $$pin -- | tar -x -C $(KERNEL_TREE); } && \
		echo $$pin > $(KERNEL_TREE)/.pin || exit 1; \
	fi
	$(KERNEL_MAKE) $(KDEFCONFIG)
	$(KERNEL_MAKE) -j$(J) zImage
	$(Q)mkdir -p $(dir $(ZIMAGE)) && cp $(KERNEL_OUT)/arch/sh/boot/zImage $(ZIMAGE)
	$(Q)$(KERNEL_MAKE) -s kernelrelease > $(ZIMAGE).release
	@echo "  kernel:  $(ZIMAGE), $$(stat -c %s $(ZIMAGE)) bytes, $$(cat $(ZIMAGE).release)"

# ------------------------------------------------------------------- U-Boot
# Phony on purpose: the only way to know whether U-Boot needs rebuilding is to
# ask its own make, which is cheap when nothing changed. The image rules below
# depend on the files it leaves behind, not on this.
uboot: $(addprefix uboot-,$(BOARDS))

# An explicit rule per board rather than a uboot-% pattern: make does not
# apply pattern rules to phony targets, so a pattern here would silently
# decide there was nothing to be done.
define uboot_rule
.PHONY: uboot-$(1)
uboot-$(1): check
	$$(MAKE) -C $$(UBOOT_SRC) O=$$(call uboot_out,$(1)) \
		CROSS_COMPILE=$$(CROSS_COMPILE) $$(UBOOT_DEFCONFIG_$(1))
	$$(MAKE) -C $$(UBOOT_SRC) O=$$(call uboot_out,$(1)) \
		CROSS_COMPILE=$$(CROSS_COMPILE) -j$$(J)
	@# The SPL is the one piece of this that cannot be checked on the board:
	@# sector 0 of it is what the ROM jumps to, and without the stub's
	@# signature there the ROM loads it and returns to its own prompt.
	@dd if=$$(call uboot_out,$(1))/spl/u-boot-spl.bin bs=512 count=1 \
		status=none | tail -c 2 | od -An -tx1 | grep -q '55 aa' || { \
		echo "ERROR: $(1)'s u-boot-spl.bin has no 0x55aa at the end of"; \
		echo "       sector 0 - the LANDISK boot stub is not linked in,"; \
		echo "       and the ROM would not boot it."; \
		exit 1; }
	@echo "  uboot:   $$(call uboot_out,$(1))/u-boot.img from $$(UBOOT_DEFCONFIG_$(1))"
endef
$(foreach b,$(BOARDS),$(eval $(call uboot_rule,$(b))))

# --------------------------------------------------------------- smolutils
smolutils: check nolibc uapi $(TARWAK)
	@[ -x "$(TARWAK)" ] || { \
		echo "no tarwak at $(TARWAK); smolutils' build needs it."; \
		echo "set TARWAK in config.mk"; exit 1; }
	$(SMOLUTILS_MAKE) sh-$(SMOL_CPU).tar

# And a copy of it, which is the point of the rule.
#
# smolutils' tar target is phony: it re-runs tarwak whether or not anything
# changed, and a tar records an mtime per member, so two archives of identical
# files differ in the first header. Depending on it directly would rebuild the
# root and both card images on every run - seventy megabytes for no change.
# What does not move unless something was actually recompiled is the binaries,
# which is what this asks about. The sub-make still runs every time, because it
# is the only thing that knows when one of them needs rebuilding.
$(O)/rootfs.tar: smolutils | $(O)
	@if [ ! -f $@ ] || [ -n "$$(find $(SMOLUTILS_DIR) -maxdepth 1 \
		\( -name '*.$(SMOL_CPU).elf' -o -name 'rootfs.tarwak.json' \) \
		-newer $@ -print -quit)" ]; then \
		printf '  root:    %s from %s\n' $@ $(SMOLUTILS_TAR); \
		cp $(SMOLUTILS_TAR) $@; \
	fi

# What the root was built from, written into the root as a text file: the
# commit of every component and the sha256 of every file. Without it a box
# cannot be asked what it is running - these roots have no package manager
# and no /etc - and the only way to find out is to rebuild candidate trees
# and compare binary hashes, which is a morning's work. See tools/stamp.py.
#
# Set empty for a root without it.
STAMP ?= /etc/version

# The components it records: a name and the checkout it was built from; an
# empty directory drops out.
#
# Only what is actually IN the root. The kernel and U-Boot live on the boot
# partition and are not rebuilt by every run that rebuilds a root, so naming
# whatever branch their checkouts happen to be on would be a claim about the
# card that is not true. Both say what they are at runtime anyway:
# /proc/version carries the kernel's git describe and U-Boot prints its own
# version at every start.
STAMP_COMPONENTS = smolutils=$(abspath $(SMOLUTILS_DIR)) \
		   smolbus=$(abspath $(SMOLBUS_DIR)) \
		   smolwebui=$(abspath $(SMOLWEBUI_DIR)) \
		   smolmqtt=$(abspath $(SMOLMQTT_DIR)) \
		   nanopb=$(abspath $(NANOPB_DIR)) \
		   nolibc=$(abspath $(NOLIBCDIR)) \
		   nolibc-extensions=$(abspath $(NOLIBCEXTDIR)) \
		   tarwak=$(abspath $(TARWAK_DIR)) \
		   landiskfuntime=$(CURDIR)

# The root itself: smolutils' tar with ROOT_EXTRA appended, made into an erofs.
# tar --append rather than unpack-and-rebuild so that what tarwak recorded -
# ownership, modes, the security.capability xattr ping needs - survives a build
# by an ordinary user. -P because the members are absolute ("/bin/ls").
# The root records this repository's commit in /etc/version, and a commit
# changes no file make looks at, so a root built before it would go on saying
# what it was built from before. .lft-state holds the commit (and whether the
# tree had changes) and is rewritten only when that differs, which is what the
# root depends on.
LFT_STATE := $(shell git rev-parse HEAD 2>/dev/null)$(if $(shell git status --porcelain --untracked-files=no 2>/dev/null),-modified)
$(BOXO)/.lft-state: FORCE | $(BOXO)
	$(Q)[ "$$(cat $@ 2>/dev/null)" = "$(LFT_STATE)" ] || echo "$(LFT_STATE)" > $@

$(BOXO)/rootfs.erofs: $(O)/rootfs.tar $(ROOT_TARS) $(ROOT_EXTRA_SRCS) \
		tools/stamp.py $(CONFIG_MK) $(BOXO)/.lft-state | $(BOXO)
	$(Q)rm -rf $(BOXO)/rootstage
	$(Q)mkdir -p $(BOXO)/rootstage
	@for pair in $(ROOT_EXTRA); do \
		dest=$${pair%%=*}; src=$${pair#*=}; \
		[ -r "$$src" ] || { echo "cannot read $$src (for $$dest)"; exit 1; }; \
		case "$$dest" in \
		/bin/*|/sbin/*|bin/*|sbin/*) mode=0555;; \
		*) mode=0444;; \
		esac; \
		install -D -m $$mode "$$src" "$(BOXO)/rootstage/$${dest#/}" || exit 1; \
		echo "  root:    /$${dest#/} from $$src"; \
	done
	$(Q)cp $(O)/rootfs.tar $@.tar
	@# Other projects' tarballs go in whole: tarwak has already laid them
	@# out, so concatenating is both less work and less to get wrong than
	@# unpacking and restaging them.
	$(Q)for t in $(ROOT_TARS); do \
		printf '  root:    + %s\n' $$t; \
		tar -APf $(abspath $@).tar $$t || exit 1; \
	done
	@# After the component tarballs and before the extras, so that it can
	@# hash everything the components put in and still be one of the files
	@# in the root itself.
	$(Q)if [ -n "$(strip $(STAMP))" ]; then \
		mkdir -p $(BOXO)/rootstage/$$(dirname $(STAMP) | sed 's|^/||') && \
		python3 -I tools/stamp.py --out $(BOXO)/rootstage/$(patsubst /%,%,$(STAMP)) \
			--boards '$(BOARDS)' --tar $(abspath $@).tar \
			$(addprefix --component ,$(STAMP_COMPONENTS)) && \
		chmod 0444 $(BOXO)/rootstage/$(patsubst /%,%,$(STAMP)) || exit 1; \
	fi
	$(Q)if [ -n "$(strip $(ROOT_EXTRA))$(strip $(STAMP))" ]; then \
		(cd $(BOXO)/rootstage && find . -type f -printf '%P\n') | \
		tar -P --append -f $(abspath $@).tar -C $(BOXO)/rootstage \
			--owner=root --group=root --transform 's|^|/|' -T -; \
	fi
	@# mkfs.erofs makes up a random filesystem UUID, which was the only
	@# thing that made two builds of the same root differ. This one is a
	@# hash of the root itself: built once with a placeholder, and the hash
	@# of that image is the UUID. Not a hash of the tar, which carries the
	@# time tarwak ran; the image does not, as mkfs.erofs gives every file
	@# SOURCE_DATE_EPOCH.
	$(Q)mkfs.erofs $(EROFS_OPTS) -U 00000000-0000-0000-0000-000000000000 \
		--tar $@ $@.tar >/dev/null && \
	uuid=$$(sha256sum < $@ | sed -E 's/^(.{8})(.{4})(.{4})(.{4})(.{12}).*/\1-\2-\3-\4-\5/') && \
	mkfs.erofs $(EROFS_OPTS) -U $$uuid --tar $@ $@.tar >/dev/null
	$(Q)rm -f $@.tar
	@echo "  root:    $@, $$(stat -c %s $@) bytes"

# The HDL boots this as a classic initrd instead, unpacked into /dev/ram0.
$(BOXO)/initrd.gz: $(BOXO)/rootfs.erofs
	$(Q)gzip -9c $< > $@
	@echo "  initrd:  $@, $$(stat -c %s $@) bytes"

# ------------------------------------------------------------ environment
# One file per board. Comments and all: it is read by a person as often as by
# U-Boot, and a card whose environment explains itself is a card somebody else
# can change.
# The kernel command line has a hard ceiling and nothing tells you when you
# cross it: sh's COMMAND_LINE_SIZE is 512, setup.c strscpy()s into a buffer
# that size, and what does not fit is simply gone. The symptom is a minion
# whose arguments were cut in half - it fails with a usage message into
# /run/smol/dungeon/<name>/err and smold, seeing it die inside a second, gives
# up on it. Paid for once on the USL-5P, with the T-SH7706LSR's console bridge
# as the casualty.
#
# U-Boot composes bootargs from rootdev, rootargs and rdargs, so this is the
# length to check.
#
# 2048 because the pinned kernel has "sh: raise COMMAND_LINE_SIZE to 2048"
# (on linux.git intern-landisk-20261222). Move the kernel pin to a tree
# without it and this has to go back to 512.
CMDLINE_MAX ?= 2048

$(BOXO)/u-boot-%.env: $(CONFIG_MK) | $(BOXO)
	@printf '  env:     %s\n' $@
	@len=$$(printf 'console=%s root=%s %s panic=10 %s' \
		'$(CONSOLE)' '$(ROOTDEV_$*)' '$(ROOTARGS_$*)' \
		'-- $(strip $(call RDARGS,$(call host_longest,$*)))' | wc -c); \
	 if [ "$$len" -gt "$(CMDLINE_MAX)" ]; then \
		echo "ERROR: $* would boot with a $$len character command line and"; \
		echo "       the kernel keeps $(CMDLINE_MAX). The tail is dropped in"; \
		echo "       silence, so a minion at the end loses its arguments and"; \
		echo "       dies with a usage message nobody reads."; \
		echo "       Shorten MINIONS, drop one, or raise COMMAND_LINE_SIZE"; \
		echo "       in the kernel and CMDLINE_MAX here."; \
		exit 1; fi; \
	 printf '  env:     %s of %s command line characters used\n' \
		"$$len" "$(CMDLINE_MAX)"
	@{ \
	  echo "# U-Boot environment for the LANDISK $*, imported from"; \
	  echo "# /u-boot.env on the boot partition at every start. One"; \
	  echo "# name=value per line, taken as written. Built-in defaults apply to"; \
	  echo "# anything left out; see include/configs/landisk.h in U-Boot."; \
	  echo "#"; \
	  echo "$(ENV_NOTE_$*)" | fold -s -w 68 | sed 's/^/# /;s/ *$$//'; \
	  echo "rootdev=$(ROOTDEV_$*)"; \
	  echo "rootargs=$(ROOTARGS_$*)"; \
	  echo "rdargs=-- $(strip $(call RDARGS,$(call host_of,$*)))"; \
	  $(if $(HOSTNAME_MAC_$*),$(call env_mac_host,$(HOSTNAME_MAC_$*))) \
	  echo "#console=$(CONSOLE)"; \
	  echo "#kernel=/boot/zImage"; \
	  echo "#ramdisk=/boot/initrd.gz"; \
	  echo "#othbootargs="; \
	  echo "#bootdelay=2"; \
	} > $@

# The lines that turn @HOST@ in rdargs into <prefix>-<MAC suffix>. setargs and
# setrdargs are U-Boot's own (include/configs/landisk.h), redefined to run
# sethost first; running it twice is harmless, as the second finds no @HOST@.
# No regex backreferences: "\1" does not survive env import and the shell's
# quoting (it came out as a literal 1), so the suffix is made by deleting the
# first three bytes and then the colons.
define env_mac_host
	  echo "# The hostname is $(1)-<last three bytes of the MAC>: @HOST@ in"; \
	  echo "# rdargs is replaced at boot, before the command line is made."; \
	  printf '%s\n' 'sethost=setexpr hostsfx sub "^..:..:..:" "" $${ethaddr}; setexpr hostsfx gsub ":" "" $${hostsfx}; setexpr rdargs gsub @HOST@ $(1)-$${hostsfx}'; \
	  printf '%s\n' 'setargs=run sethost; setenv bootargs console=$${console} root=$${rootdev} $${rootargs} panic=10 $${othbootargs} $${rdargs}'; \
	  printf '%s\n' 'setrdargs=run sethost; setenv bootargs console=$${console} panic=10 $${othbootargs} $${rdargs}';
endef

# make keeps these around rather than deleting them as an intermediate: the
# environment on a card is a thing to read, and a card whose environment can
# only be seen by mounting it is a card nobody will look at.
.PRECIOUS: $(BOXO)/u-boot-%.env

# ------------------------------------------------------------------- images
# One rule for both boards: the difference between them is the U-Boot that
# goes on, how the image is sized, and what the environment says.
.SECONDEXPANSION:

$(BOXO)/%.img: tools/mkcard.py $(O)/uboot-%/u-boot.img \
		$(O)/uboot-%/spl/u-boot-spl.bin $(BOXO)/u-boot-%.env \
		$(ZIMAGE) $$(BOOT_DEPS_$$*) $(CONFIG_MK) | $(BOXO)
	python3 tools/mkcard.py -o $@ \
		--spl $(O)/uboot-$*/spl/u-boot-spl.bin \
		--part-start $(PART_START) \
		$(foreach p,$(PARTS_$*),--part $(p)) \
		$(CARD_ARGS_$*) \
		u-boot.img=$(O)/uboot-$*/u-boot.img \
		$(BOOT_FILES_$*) \
		$(BOOT_EXTRA)
	@echo
	@echo "Write it with, for example:"
	@echo "  dd if=$@ of=/dev/sdX bs=1M conv=fsync status=progress"
	@echo "and read 'Using it' in README.md."

# U-Boot's own make leaves these; `make uboot` is what runs it. If they are
# missing, say so rather than letting make complain about a missing rule.
$(O)/uboot-%/u-boot.img $(O)/uboot-%/spl/u-boot-spl.bin:
	@echo "$@ is not built yet - run 'make uboot-$*' (or 'make world')"
	@exit 1

# The kernel, same.
$(ZIMAGE):
	@echo "$@ is not built yet - run 'make kernel' (or 'make world')"
	@exit 1

# ------------------------------------------------------------------ release
# One box's card, packaged so it can be traced back and built again:
#
#   make release BOX=usl5p
#
# writes RELEASE_DIR/<box>-<landiskfuntime commit>/ with the image (gzip -n,
# so no name or time is stored in it), a MANIFEST of everything that went into
# it - the exact commit of every component from the lock, the nolibc pin,
# the kernel's release and hash, U-Boot's hashes, SOURCE_DATE_EPOCH, the
# compiler and mkfs.erofs - and SHA256SUMS. landiskfuntime itself has to be
# committed and clean, or the commit in the name would not say what built it;
# RELEASE_DIRTY=1 builds one anyway and says so in the name.
RELEASE_DIR   ?= $(O)/release
RELEASE_DIRTY ?=
# The MANIFEST says which commits a rebuild from public repositories alone
# would find, asking GitHub; RELEASE_PUBLIC=no for a release made offline.
RELEASE_PUBLIC ?= yes
lft_commit = $(shell git rev-parse --short=12 HEAD)$(if $(shell git status --porcelain --untracked-files=no),-dirty)

release: cards
	@[ -n "$(BOX)" ] || { echo "make release needs BOX=<name>; see boxes/README"; exit 1; }
	@[ -z "$(findstring -dirty,$(lft_commit))" ] || [ -n "$(RELEASE_DIRTY)" ] || { \
		echo "landiskfuntime has uncommitted changes: commit them, or"; \
		echo "RELEASE_DIRTY=1 for a release whose name says so"; exit 1; }
	$(Q)d=$(RELEASE_DIR)/$(BOX)-$(lft_commit); img=$(BOX)-$(lft_commit).img; \
	rm -rf $$d && mkdir -p $$d && \
	gzip -9n < $(BOXO)/$(BOX_BOARD).img > $$d/$$img.gz && \
	{ \
	  echo "box               $(BOX) (board $(BOX_BOARD))"; \
	  echo "landiskfuntime    $$(git rev-parse HEAD)$(if $(findstring -dirty,$(lft_commit)), with uncommitted changes)"; \
	  echo "image             $$img, $$(stat -c %s $(BOXO)/$(BOX_BOARD).img) bytes, sha256 $$(sha256sum < $(BOXO)/$(BOX_BOARD).img | cut -d' ' -f1)"; \
	  echo "SOURCE_DATE_EPOCH $(SOURCE_DATE_EPOCH) ($$(date -u -d @$(SOURCE_DATE_EPOCH)))"; \
	  echo; echo "# landiskfuntime.lock"; grep -v '^#' landiskfuntime.lock; \
	  echo "nolibc             $$($(REPOS) version nolibc)  # from linux"; \
	  echo; echo "# what is on the card"; \
	  echo "kernel            $$(cat $(ZIMAGE).release 2>/dev/null || echo 'release unknown: not built by make kernel'), sha256 $$(sha256sum < $(ZIMAGE) | cut -d' ' -f1)"; \
	  echo "u-boot.img        sha256 $$(sha256sum < $(O)/uboot-$(BOX_BOARD)/u-boot.img | cut -d' ' -f1)"; \
	  echo "u-boot-spl.bin    sha256 $$(sha256sum < $(O)/uboot-$(BOX_BOARD)/spl/u-boot-spl.bin | cut -d' ' -f1)"; \
	  echo "rootfs.erofs      sha256 $$(sha256sum < $(BOXO)/rootfs.erofs | cut -d' ' -f1) (its /etc/version lists every file)"; \
	  echo; echo "# what built it"; \
	  echo "compiler          $$($(CROSS_COMPILE)gcc --version | head -1), sha256 $$(sha256sum < $$(command -v $(CROSS_COMPILE)gcc) | cut -d' ' -f1)"; \
	  echo "mkfs.erofs        $$(mkfs.erofs -V 2>&1 | head -1)"; \
	  echo; echo "# which of those commits are on public repositories (make public)"; \
	  $(if $(filter no,$(RELEASE_PUBLIC)),echo "not checked (RELEASE_PUBLIC=no)",$(REPOS) public || echo "could not check"); \
	  echo; echo "# the build host (tools/hostinfo.sh; compare BUILD-HOST)"; \
	  sh tools/hostinfo.sh; \
	} > $$d/MANIFEST && \
	(cd $$d && sha256sum $$img.gz MANIFEST > SHA256SUMS) && \
	echo "  release: $$d" && cat $$d/MANIFEST

# What the build host is: see BUILD-HOST, which is this on the last host known
# to build every card.
host-info:
	@sh tools/hostinfo.sh

# ------------------------------------------------------------- repro-check
# Build a box's card twice from clean, in two fresh output directories, and
# compare them byte for byte: what says the build is reproducible, as against
# hoping it is. Between the two, the component builds in the trees under SRC
# are removed (git clean), so the second run compiles everything again rather
# than finding the first run's binaries; a tree config.mk points elsewhere is
# somebody's and is left alone, which the check says. The kernel is the one
# in $(ZIMAGE): building it twice is a check of its own (`make kernel` with
# two KERNEL_TREE/KERNEL_OUT) and a slow one.
#
# On a difference it says which part of the card: SPL, a partition, and for
# the root, which files (from each root's /etc/version).
REPRO_TREES = $(SMOLUTILS_DIR) $(SMOLBUS_DIR) $(SMOLWEBUI_DIR) $(SMOLMQTT_DIR)

repro-check:
	@[ -n "$(BOX)" ] || { echo "make repro-check needs BOX=<name>"; exit 1; }
	@[ -f "$(ZIMAGE)" ] || { echo "no $(ZIMAGE): make kernel first"; exit 1; }
	$(Q)for run in 1 2; do \
		for t in $(REPRO_TREES); do \
			case "$$(realpath -m $$t)/" in \
			"$$(realpath -m $(SRC))"/*) git -C $$t clean -xfdq ;; \
			*) echo "  repro:   $$t is not under $(SRC); its binaries are reused";; \
			esac; \
		done; \
		rm -rf $(O)/repro-$$run; mkdir -p $(O); \
		echo "  repro:   build $$run of $(BOX) in $(O)/repro-$$run"; \
		$(MAKE) --no-print-directory BOX=$(BOX) O=$(O)/repro-$$run \
			ZIMAGE=$(abspath $(ZIMAGE)) uboot-$(BOX_BOARD) cards \
			> $(O)/repro-$$run.log 2>&1 || { \
			echo "build $$run failed: $(O)/repro-$$run.log"; exit 1; }; \
	done
	$(Q)python3 -I tools/reprocmp.py $(O)/repro-1/$(BOX) $(O)/repro-2/$(BOX) $(BOX_BOARD)

# --------------------------------------------------------------------- qemu
# A smoke test for an image without a board: QEMU's r2d is a different machine
# with the same CPU, and the fake ROM in landisk/qemu-ipl answers the trapa
# #0x3f services the SPL uses, so ROM -> SPL -> ext4 -> U-Boot proper can be
# run here. It stops being useful after that: the r2d's IDE registers are
# nowhere near the LANDISK's, so U-Boot proper finds no disk and the kernel on
# the image is never loaded.
QEMU        ?= qemu-system-sh4
# The fake ROM, built from tools/qemu-ipl with the pinned toolchain.
FAKEIPL_BIN ?= $(O)/qemu-ipl/fakeipl.bin

$(O)/qemu-ipl/fakeipl.bin: $(wildcard tools/qemu-ipl/*) | $(O)
	$(Q)mkdir -p $(O)/qemu-ipl
	$(Q)$(MAKE) -s -C tools/qemu-ipl CROSS_COMPILE=$(CROSS_COMPILE) OUT=$(abspath $(O))/qemu-ipl
	@echo "  qemu:    $@, the fake ROM"

qemu-%: $(BOXO)/%.img $(FAKEIPL_BIN)
	@truncate -s 16M $(BOXO)/fakeipl-flash.img
	@dd if=$(FAKEIPL_BIN) of=$(BOXO)/fakeipl-flash.img conv=notrunc status=none
	@echo "  qemu:    $*; expect ROM -> SPL -> U-Boot prompt. ctrl-a x to quit."
	$(QEMU) -M r2d -nographic \
		-drive if=pflash,format=raw,file=$(BOXO)/fakeipl-flash.img \
		-drive if=ide,format=raw,file=$(BOXO)/$*.img,snapshot=on \
		-netdev user,id=n0 -device rtl8139,netdev=n0,romfile= \
		-serial null -serial mon:stdio -monitor none

# Boot the card under QEMU and check the command line it would boot with,
# hostname included, for a made-up MAC: tools/qemucheck.py. The board is the
# box's, or usl5p without a box.
QEMU_CHECK_MAC ?= 00:a0:b0:12:34:56
QBOARD = $(or $(BOX_BOARD),usl5p)

qemu-check: $(BOXO)/$(QBOARD).img $(BOXO)/u-boot-$(QBOARD).env $(FAKEIPL_BIN)
	$(Q)host=$(if $(HOSTNAME_MAC_$(QBOARD)),$(HOSTNAME_MAC_$(QBOARD))-$$(echo $(QEMU_CHECK_MAC) | cut -d: -f4-6 | tr -d :),$(HOSTNAME_$(QBOARD))); \
	python3 -I tools/qemucheck.py --qemu $(QEMU) --fakeipl $(FAKEIPL_BIN) \
		--image $(BOXO)/$(QBOARD).img --env $(BOXO)/u-boot-$(QBOARD).env \
		--mac $(QEMU_CHECK_MAC) --expect $$host

$(O):
	mkdir -p $(O)

ifneq ($(BOXO),$(O))
$(BOXO):
	mkdir -p $(BOXO)
endif

clean:
	rm -rf $(O)

help:
	@echo "make toolchain     fetch and unpack the pinned cross compiler"
	@echo "make import        the trees, at the commits in landiskfuntime.lock, into $(SRC)"
	@echo "make update        trees to their manifest versions (branch tips), new lock"
	@echo "make pins          whether the trees the build uses are on their commits"
	@echo "make kernel        the pinned kernel -> $(ZIMAGE)"
	@echo "make uboot         U-Boot for both boards"
	@echo "make BOX=<box> cards    that box's card, in $(O)/<box>/ (boxes/*.mk)"
	@echo "make BOX=<box> release  the card, packaged with a MANIFEST"
	@echo "make BOX=<box> repro-check  build the card twice from clean, compare"
	@echo "make world         kernel, both U-Boots, and the images"
	@echo "make qemu-usl5p    boot an image under QEMU to the U-Boot prompt"
	@echo "make BOX=<box> qemu-check  boot the card under QEMU, check its command line"
	@echo "make check         configuration, toolchain and pins, before anything slow"
	@echo "make toolchain-verify  the installed compiler against the pinned tarball"
	@echo "make clean         remove $(O)"
	@echo
	@echo "where things are: config.mk (see config.mk.example); what goes on a"
	@echo "box: boxes/<name>.mk"
