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
# Copy config.mk.example to config.mk and point it at your trees first;
# `make world` then builds everything, and `make` on its own assembles the
# images out of what is already built.

-include config.mk

O ?= out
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
CONFIG_MK = $(wildcard config.mk) Makefile

# ---------------------------------------------------------------- toolchain
# Any sh4 cross compiler that can build the kernel and link nolibc static
# binaries. The kernel is built for SH-4 and runs on both boards.
CROSS_COMPILE ?=

# ------------------------------------------------------------------- pieces
# Checkouts, by default beside this one, which is how the smol* projects find
# each other: nothing is installed anywhere and there is no pkg-config, just
# paths. `make fetch` can clone them for you.
UBOOT_SRC     ?= ../u-boot
KERNEL_SRC    ?= ../linux
SMOLUTILS_DIR ?= ../smolutils

# smolutils' build wants these; the kernel tree has both if nothing else does.
UAPIDIR      ?= $(KERNEL_OUT)/uapi/include
NOLIBCDIR    ?= $(KERNEL_SRC)/tools/include/nolibc
NOLIBCEXTDIR ?= ../nolibc-extensions
# tarwak lays the rootfs out; smolutils' build errors without it.
TARWAK       ?= ../tarwak/build/tarwak

# ------------------------------------------------------------------- kernel
# One kernel for both boards: the LANDISK is a legacy SH board, so there is no
# device tree to match to a model, and the CF window and the PCI IDE
# controller are both in landisk_defconfig. Built out of tree by default, so
# building here leaves KERNEL_SRC's own .config and objects alone.
KDEFCONFIG ?= landisk_defconfig
KERNEL_OUT ?= $(abspath $(O))/kernel
ZIMAGE     ?= $(KERNEL_OUT)/arch/sh/boot/zImage

KERNEL_MAKE = $(MAKE) -C $(KERNEL_SRC) ARCH=sh O=$(KERNEL_OUT) \
	CROSS_COMPILE=$(CROSS_COMPILE)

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
# Both come from checkouts beside this one and go into the root as the tarwak
# tarballs their own builds produce, so the paths and modes are theirs rather
# than something guessed here. Set SMOLWEBUI_DIR empty for a card without it.
SMOLWEBUI_DIR ?= ../smolwebui
SMOLBUS_DIR   ?= ../smolbus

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
SMOLMQTT_DIR  ?= ../smolmqtt

# How every smol* project here is built: one arch, one toolchain, and paths to
# the siblings. NOPIE because upstream nolibc cannot self-relocate yet.
SMOL_MAKE = $(MAKE) SMOL_ARCH=$(SMOL_CPU) NOPIE=1 \
	CROSS_COMPILE=$(CROSS_COMPILE) UAPIDIR=$(abspath $(UAPIDIR)) \
	NOLIBCDIR=$(abspath $(NOLIBCDIR)) \
	NOLIBCEXTDIR=$(abspath $(NOLIBCEXTDIR)) \
	SMOLUTILSDIR=$(abspath $(SMOLUTILS_DIR)) TARWAK=$(abspath $(TARWAK))

ifneq ($(strip $(SMOLWEBUI_DIR)),)
ROOT_TARS += $(O)/smolbus.$(SMOL_CPU).tar $(O)/smolwebui.$(SMOL_CPU).tar
endif

ifneq ($(strip $(SMOLMQTT_DIR)),)
ROOT_TARS += $(O)/smolmqtt.$(SMOL_CPU).tar
endif

.PHONY: smolwebui
smolwebui: check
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
smolmqtt: check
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
BOOT_FILES_hdl = u-boot.env=$(O)/u-boot-hdl.env \
		 boot/zImage=$(ZIMAGE) \
		 boot/initrd.gz=$(O)/initrd.gz
BOOT_DEPS_hdl  = $(O)/initrd.gz
CARD_ARGS_hdl ?=

# The USL-5P's image is a whole CompactFlash card, so it is sized from the
# card rather than the other way round - `blockdev --getsz /dev/sdX`, or
# --getsize64 divided by 512. The default is the 64 MB card a stock USL-5P
# ships with.
#
# Its layout is A/B: a FAT partition with U-Boot, its environment and the
# kernel on it - FAT because anything can write one, including the SPL, which
# is smaller for reading FAT than ext4 - and then two root partitions, each
# holding a read-only erofs image written to the partition raw. An update is
# written into whichever one is not running, and ${rootdev} in u-boot.env says
# which that is. The rest of the card is left unallocated: it is the owner's,
# and a partition table that claims it would have to be rewritten to use it.
CARD_SECTORS_usl5p ?= 125184
FAT_MB_usl5p       ?= 16
ROOT_MB_usl5p      ?= 8
PARTS_usl5p        ?= fat16,$(FAT_MB_usl5p)M \
		      raw,$(ROOT_MB_usl5p)M,$(O)/rootfs.erofs \
		      raw,$(ROOT_MB_usl5p)M,$(O)/rootfs.erofs
BOOT_FILES_usl5p    = u-boot.env=$(O)/u-boot-usl5p.env \
		      boot/zImage=$(ZIMAGE)
BOOT_DEPS_usl5p     = $(O)/rootfs.erofs
CARD_ARGS_usl5p    ?= --card-sectors $(CARD_SECTORS_usl5p)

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

# ---------------------------------------------------------------- the targets
.PHONY: all cards world $(BOARDS) kernel uboot \
	smolutils check fetch clean help

all: cards

cards: $(foreach b,$(BOARDS),$(O)/$(b).img)

hdl:   $(O)/hdl.img
usl5p: $(O)/usl5p.img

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
	@for d in $(UBOOT_SRC) $(KERNEL_SRC) $(SMOLUTILS_DIR); do \
		[ -d "$$d" ] || { echo "landiskfuntime: no checkout at $$d"; \
			echo "(set it in config.mk, or try 'make fetch')"; exit 1; }; done
	@command -v $(CROSS_COMPILE)gcc >/dev/null || { \
		echo "landiskfuntime: no $(CROSS_COMPILE)gcc on PATH"; exit 1; }
	@for t in mke2fs e2fsck debugfs mkfs.erofs; do \
		command -v $$t >/dev/null || PATH=$$PATH:/sbin:/usr/sbin command -v $$t >/dev/null || { \
			echo "landiskfuntime: $$t is not installed"; exit 1; }; done
	@echo "  ok:      toolchain $(CROSS_COMPILE)gcc, trees and host tools are there"

# ------------------------------------------------------------------- kernel
kernel: check
	$(KERNEL_MAKE) $(KDEFCONFIG)
	$(KERNEL_MAKE) -j$(J) zImage
	$(KERNEL_MAKE) INSTALL_HDR_PATH=$(KERNEL_OUT)/uapi headers_install
	@echo "  kernel:  $(ZIMAGE), $$(stat -c %s $(ZIMAGE)) bytes"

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
smolutils: check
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
		   landiskfuntime=$(CURDIR)

# The root itself: smolutils' tar with ROOT_EXTRA appended, made into an erofs.
# tar --append rather than unpack-and-rebuild so that what tarwak recorded -
# ownership, modes, the security.capability xattr ping needs - survives a build
# by an ordinary user. -P because the members are absolute ("/bin/ls").
$(O)/rootfs.erofs: $(O)/rootfs.tar $(ROOT_TARS) $(ROOT_EXTRA_SRCS) \
		tools/stamp.py $(CONFIG_MK) | $(O)
	$(Q)rm -rf $(O)/rootstage
	$(Q)mkdir -p $(O)/rootstage
	@for pair in $(ROOT_EXTRA); do \
		dest=$${pair%%=*}; src=$${pair#*=}; \
		[ -r "$$src" ] || { echo "cannot read $$src (for $$dest)"; exit 1; }; \
		case "$$dest" in \
		/bin/*|/sbin/*|bin/*|sbin/*) mode=0555;; \
		*) mode=0444;; \
		esac; \
		install -D -m $$mode "$$src" "$(O)/rootstage/$${dest#/}" || exit 1; \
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
		mkdir -p $(O)/rootstage/$$(dirname $(STAMP) | sed 's|^/||') && \
		python3 -I tools/stamp.py --out $(O)/rootstage/$(patsubst /%,%,$(STAMP)) \
			--boards '$(BOARDS)' --tar $(abspath $@).tar \
			$(addprefix --component ,$(STAMP_COMPONENTS)) && \
		chmod 0444 $(O)/rootstage/$(patsubst /%,%,$(STAMP)) || exit 1; \
	fi
	$(Q)if [ -n "$(strip $(ROOT_EXTRA))$(strip $(STAMP))" ]; then \
		(cd $(O)/rootstage && find . -type f -printf '%P\n') | \
		tar -P --append -f $(abspath $@).tar -C $(O)/rootstage \
			--owner=root --group=root --transform 's|^|/|' -T -; \
	fi
	$(Q)mkfs.erofs $(EROFS_OPTS) --tar $@ $@.tar >/dev/null
	$(Q)rm -f $@.tar
	@echo "  root:    $@, $$(stat -c %s $@) bytes"

# The HDL boots this as a classic initrd instead, unpacked into /dev/ram0.
$(O)/initrd.gz: $(O)/rootfs.erofs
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
CMDLINE_MAX ?= 512

$(O)/u-boot-%.env: $(CONFIG_MK) | $(O)
	@printf '  env:     %s\n' $@
	@len=$$(printf 'console=%s root=%s %s panic=10 %s' \
		'$(CONSOLE)' '$(ROOTDEV_$*)' '$(ROOTARGS_$*)' \
		'-- $(strip $(call RDARGS,$(HOSTNAME_$*)))' | wc -c); \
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
	  echo "# name=value per line, no quotes. Built-in defaults apply to"; \
	  echo "# anything left out; see include/configs/landisk.h in U-Boot."; \
	  echo "#"; \
	  echo "$(ENV_NOTE_$*)" | fold -s -w 68 | sed 's/^/# /;s/ *$$//'; \
	  echo "rootdev=$(ROOTDEV_$*)"; \
	  echo "rootargs=$(ROOTARGS_$*)"; \
	  echo "rdargs=-- $(strip $(call RDARGS,$(HOSTNAME_$*)))"; \
	  echo "#console=$(CONSOLE)"; \
	  echo "#kernel=/boot/zImage"; \
	  echo "#ramdisk=/boot/initrd.gz"; \
	  echo "#othbootargs="; \
	  echo "#bootdelay=2"; \
	} > $@

# make keeps these around rather than deleting them as an intermediate: the
# environment on a card is a thing to read, and a card whose environment can
# only be seen by mounting it is a card nobody will look at.
.PRECIOUS: $(O)/u-boot-%.env

# ------------------------------------------------------------------- images
# One rule for both boards: the difference between them is the U-Boot that
# goes on, how the image is sized, and what the environment says.
.SECONDEXPANSION:

$(O)/%.img: tools/mkcard.py $(O)/uboot-%/u-boot.img \
		$(O)/uboot-%/spl/u-boot-spl.bin $(O)/u-boot-%.env \
		$(ZIMAGE) $$(BOOT_DEPS_$$*) $(CONFIG_MK) | $(O)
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

# -------------------------------------------------------------------- fetch
# Clone or update the three trees this builds from. The default remotes are
# the local bare repositories on this machine; point them somewhere else in
# config.mk, which is also where to put a branch other than master.
UBOOT_REPO     ?= /workspace/git/u-boot.git
UBOOT_REF      ?= master
KERNEL_REPO    ?= /workspace/git/linux.git
KERNEL_REF     ?= master
SMOLUTILS_REPO ?= /workspace/git/smolutils.git
SMOLUTILS_REF  ?= master

# A kernel clone is gigabytes; --reference shares the objects with a clone that
# is already on the machine, if LINUX_REFERENCE points at one.
LINUX_REFERENCE ?=

# A tree that is already here is fetched but not moved: it may have somebody's
# work in it, and this is a build system, not a checkout manager. It says what
# the tree is on so a surprise is visible.
define fetch_one
	@if [ -d "$(1)/.git" ]; then \
		echo "  fetch:   $(1) <- $(2) $(3)"; \
		git -C "$(1)" fetch -q "$(2)" "$(3)" || exit 1; \
		echo "           tree is on $$$$(git -C "$(1)" describe --all --dirty --always); FETCH_HEAD is $$$$(git -C "$(1)" rev-parse --short FETCH_HEAD)"; \
		echo "           checkout left alone; 'git -C $(1) checkout $(3)' to move it"; \
	else \
		echo "  clone:   $(2) $(3) -> $(1)"; \
		git clone $(4) --branch "$(3)" "$(2)" "$(1)"; \
	fi

endef

fetch:
	$(call fetch_one,$(UBOOT_SRC),$(UBOOT_REPO),$(UBOOT_REF),)
	$(call fetch_one,$(KERNEL_SRC),$(KERNEL_REPO),$(KERNEL_REF),$(if $(LINUX_REFERENCE),--reference $(LINUX_REFERENCE),))
	$(call fetch_one,$(SMOLUTILS_DIR),$(SMOLUTILS_REPO),$(SMOLUTILS_REF),)

# --------------------------------------------------------------------- qemu
# A smoke test for an image without a board: QEMU's r2d is a different machine
# with the same CPU, and the fake ROM in landisk/qemu-ipl answers the trapa
# #0x3f services the SPL uses, so ROM -> SPL -> ext4 -> U-Boot proper can be
# run here. It stops being useful after that: the r2d's IDE registers are
# nowhere near the LANDISK's, so U-Boot proper finds no disk and the kernel on
# the image is never loaded.
QEMU        ?= qemu-system-sh4
FAKEIPL_BIN ?=

qemu-%: $(O)/%.img
	@[ -n "$(FAKEIPL_BIN)" ] || { \
		echo "set FAKEIPL_BIN to the fake IPL (landisk/qemu-ipl/fakeipl.bin)"; \
		exit 1; }
	@truncate -s 16M $(O)/fakeipl-flash.img
	@dd if=$(FAKEIPL_BIN) of=$(O)/fakeipl-flash.img conv=notrunc status=none
	@echo "  qemu:    $*; expect ROM -> SPL -> U-Boot prompt. ctrl-a x to quit."
	$(QEMU) -M r2d -nographic \
		-drive if=pflash,format=raw,file=$(O)/fakeipl-flash.img \
		-drive if=ide,format=raw,file=$(O)/$*.img,snapshot=on \
		-netdev user,id=n0 -device rtl8139,netdev=n0,romfile= \
		-serial null -serial mon:stdio -monitor none

$(O):
	mkdir -p $(O)

clean:
	rm -rf $(O)

help:
	@echo "make world      build the kernel, both U-Boots, and both images"
	@echo "make            assemble $(O)/hdl.img and $(O)/usl5p.img from what"
	@echo "                is already built (default)"
	@echo "make hdl        just the HDL image"
	@echo "make usl5p      just the USL-5P image (CARD_SECTORS_usl5p=$(CARD_SECTORS_usl5p))"
	@echo "make kernel     build the kernel and install its UAPI headers"
	@echo "make uboot      build U-Boot for both boards"
	@echo "make smolutils  build the root filesystem"
	@echo "make smolwebui  build the web interface and the bus it uses"
	@echo "make smolmqtt   build serial2mqtt and the other MQTT bridges"
	@echo "make fetch      clone or update the trees in UBOOT_SRC, KERNEL_SRC,"
	@echo "                SMOLUTILS_DIR"
	@echo "make qemu-hdl   boot an image under QEMU as far as the U-Boot"
	@echo "make qemu-usl5p prompt, with no board (needs FAKEIPL_BIN)"
	@echo "make check      check the configuration before building anything"
	@echo "make clean      remove $(O)"
	@echo
	@echo "configuration comes from config.mk; see config.mk.example"
