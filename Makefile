# SPDX-License-Identifier: GPL-2.0
#
# landiskfuntime: bootable disk images for the I-O DATA LANDISK boxes, built
# from U-Boot, Linux and smolutils. Two boards, one image each:
#
#   hdl     the HDL series (SH7751R, disk on an Artop IDE controller on PCI).
#           The image is the front of a disk: SPL, then a 64 MiB boot
#           partition. The root is an erofs initrd.
#   usl5p   the USL-5P (same board, no PCI IDE; it boots from the
#           CompactFlash socket on area 5). The image is SPL, a FAT boot
#           partition and two erofs root partitions, A and B.
#
# Both boot ROM -> SPL -> U-Boot -> kernel, to a shell on the serial console.
# See README.md.
#
# `make toolchain import kernel`, then `make BOX=usl5p uboot-usl5p cards`.

-include config.mk

O ?= out

# ---------------------------------------------------------------------- boxes
# boxes/<name>.mk says what goes on a card: which board, what it starts at
# boot, which broker it reports to. config.mk says only where things are on
# the build machine.
#
#   make BOX=usl5p                  the image every USL-5P runs, in $(O)/usl5p/
#
# What differs per box (environment, root, image) is built in BOXO, so two
# boxes never share a file whose content differs; what they share (kernel,
# U-Boot, component tarballs) stays in O.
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

# config.mk, this Makefile and the box file change what goes into an image
# without changing any input file, so the images depend on them.
CONFIG_MK = $(wildcard config.mk) Makefile $(if $(BOX),boxes/$(BOX).mk)

# ------------------------------------------------------------ reproducibility
# The time that goes into an image instead of the build's: U-Boot's version
# string, smold's banner, the kernel's version, the FAT timestamps. It is the
# date of the last commit to landiskfuntime.repos; set it in the environment
# to override.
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
# kernel.org's crosstool GCC and binutils, no libc, fetched by `make
# toolchain` and checked against TOOLCHAIN_SHA256. The tarball stays in
# TOOLCHAIN_DIR so `make toolchain-verify` can compare an installed compiler
# with it.
#
# TOOLCHAIN_SHA256 has not been checked against kernel.org's signed list,
#   https://mirrors.edge.kernel.org/pub/tools/crosstool/files/bin/x86_64/16.2.0/sha256sums.asc
# Do that when changing it.
TOOLCHAIN_VER    ?= 16.2.0
TOOLCHAIN_TARGET ?= sh4-linux
TOOLCHAIN_HOST   ?= x86_64
TOOLCHAIN_SHA256 ?= 269bb001ec11eaceab1cef3ee1280eef4339679ea1353558939a51305d141de7
TOOLCHAIN_DIR    ?= toolchain
TOOLCHAIN_TAR     = $(TOOLCHAIN_HOST)-gcc-$(TOOLCHAIN_VER)-nolibc-$(TOOLCHAIN_TARGET).tar.gz
TOOLCHAIN_URL     = https://mirrors.edge.kernel.org/pub/tools/crosstool/files/bin/$(TOOLCHAIN_HOST)/$(TOOLCHAIN_VER)/$(TOOLCHAIN_TAR)
TOOLCHAIN_ROOT    = $(abspath $(TOOLCHAIN_DIR))/gcc-$(TOOLCHAIN_VER)-nolibc/$(TOOLCHAIN_TARGET)

# Set elsewhere in config.mk, `make check` still requires the pinned version
# and target; `make toolchain-verify` checks the binaries.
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

# For the smol* builds: the UAPI headers at the kernel's pin and nolibc at
# the manifest's nolibc pin, both taken from the kernel's repository with git
# archive (no checkout, no kernel build). Set either in config.mk to use
# something else; the build says so.
UAPIDIR      ?= $(O)/uapi/include
NOLIBCDIR    ?= $(O)/nolibc
NOLIBCEXTDIR ?= $(SRC)/nolibc-extensions
# tarwak lays the root out; built with meson in its own tree if missing.
TARWAK_DIR   ?= $(SRC)/tarwak
TARWAK       ?= $(TARWAK_DIR)/build/tarwak

# ------------------------------------------------------------------- kernel
# One kernel for both boards: landisk_defconfig has both the CF window and
# the PCI IDE controller, and there is no device tree.
#
# The pinned commit is exported from KERNEL_SRC's repository with git archive
# into KERNEL_TREE and built out of tree in KERNEL_OUT, so KERNEL_SRC can be
# an objects-only clone and its checkout does not matter. Only $(O)/zImage is
# kept; KERNEL_TREE and KERNEL_OUT can be somewhere temporary.
KDEFCONFIG  ?= landisk_defconfig
KERNEL_TREE ?= $(abspath $(O))/linux-src
KERNEL_OUT  ?= $(abspath $(O))/kernel
ZIMAGE      ?= $(abspath $(O))/zImage

# Of every other architecture and of these subtrees the export takes only
# Kconfig, Makefile* and Kbuild files and syscall tables (*.tbl), which the
# configuration reads even when nothing in them is built (scripts/
# checksyscalls reads x86's table, fs/hostfs includes arch/um's
# Makefile.rules). That leaves out about 800 MB of a 1450 MB tree. A
# configuration that builds anything in them stops on a missing source file.
KERNEL_STUB_DIRS ?= Documentation drivers/gpu drivers/media drivers/accel \
	drivers/infiniband drivers/iio drivers/staging sound/soc sound/pci \
	tools/perf tools/testing

# uname -r as a git checkout would give it, <version>-g<12 digits of the pin>;
# an exported tree has no git for setlocalversion.
KERNEL_LOCALVERSION ?= -g$(shell $(REPOS) version linux | cut -c1-12)

KERNEL_MAKE = $(MAKE) -C $(KERNEL_TREE) ARCH=sh O=$(KERNEL_OUT) \
	CROSS_COMPILE=$(CROSS_COMPILE) LOCALVERSION=$(KERNEL_LOCALVERSION)

# ------------------------------------------------------------------- U-Boot
# Per board, out of tree: the defconfigs differ in the ATA window and the
# USL-5P's devicetree has the CF node.
UBOOT_DEFCONFIG_hdl   ?= landisk_defconfig
UBOOT_DEFCONFIG_usl5p ?= landisk_usl5p_defconfig

uboot_out  = $(abspath $(O))/uboot-$(1)
UBOOT_IMG   = $(O)/uboot-$(1)/u-boot.img
UBOOT_SPL   = $(O)/uboot-$(1)/spl/u-boot-spl.bin

# ------------------------------------------------------------------- smolutils
# The root is an erofs: on the USL-5P written raw to a partition, on the HDL
# loaded as a classic initrd into /dev/ram0.
SMOL_CPU ?= sh4
SMOLUTILS_TAR = $(SMOLUTILS_DIR)/sh-$(SMOL_CPU).tar

# The same as smolutils' own EROFS_CMD.
EROFS_OPTS ?= -E force-inode-compact,all-fragments,dedupe -zlz4hc

# More files for the root, as <path on the root>=<file here>. Files under
# /bin or /sbin are installed executable, anything else read only. They are
# appended to smolutils' tar, so the ownership and capabilities tarwak put in
# it survive an unprivileged build.
ROOT_EXTRA ?=

ROOT_EXTRA_SRCS = $(foreach p,$(ROOT_EXTRA),$(word 2,$(subst =, ,$(p))))

SMOLUTILS_MAKE = $(MAKE) -C $(SMOLUTILS_DIR) -f Makefile.sh CPU=$(SMOL_CPU) \
	CROSS_COMPILE=$(CROSS_COMPILE) UAPIDIR=$(abspath $(UAPIDIR)) \
	NOLIBCDIR=$(abspath $(NOLIBCDIR)) NOLIBCEXTDIR=$(abspath $(NOLIBCEXTDIR)) \
	TARWAK=$(abspath $(TARWAK))

# ---------------------------------------------------------------- smolwebui
# The box's web interface and the bus under it: smolbus_broker carries the
# messages, smolwebui_server serves the page, and programs register their
# widgets with the broker. Both go into the root as the tarwak tarballs their
# own builds produce. Set SMOLWEBUI_DIR empty for a card without them.
SMOLWEBUI_DIR ?= $(SRC)/smolwebui
SMOLBUS_DIR   ?= $(SRC)/smolbus

# smolmqtt: the MQTT client and the bridges over it - bridged and serial2mqtt,
# which carry the serial consoles of USB-serial adapters plugged into a
# USL-5P, beacon and file2mqtt. smolwebui is built against it too
# (smolwebui_console).
SMOLMQTT_DIR  ?= $(SRC)/smolmqtt

# nanopb's runtime, for bridged's protobuf messages. The generated code is
# committed in smolmqtt, so no protoc is needed.
NANOPB_DIR    ?= $(SRC)/nanopb

# How every smol* project is built. NOPIE because nolibc cannot
# self-relocate.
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
		echo "no smolmqtt checkout at $(SMOLMQTT_DIR); smolwebui is"; \
		echo "built against it."; exit 1; }
	$(SMOL_MAKE) -C $(SMOLBUS_DIR) smolbus.$(SMOL_CPU).tar
	$(SMOL_MAKE) -C $(SMOLWEBUI_DIR) \
		SMOLBUSDIR=$(abspath $(SMOLBUS_DIR)) \
		SMOLMQTTDIR=$(abspath $(SMOLMQTT_DIR)) \
		smolwebui.$(SMOL_CPU).tar

.PHONY: smolmqtt
smolmqtt: check nolibc uapi
	@[ -d "$(SMOLMQTT_DIR)" ] || { \
		echo "no smolmqtt checkout at $(SMOLMQTT_DIR); set SMOLMQTT_DIR"; \
		echo "empty for a card without it."; exit 1; }
	$(SMOL_MAKE) -C $(SMOLMQTT_DIR) smolmqtt.$(SMOL_CPU).tar

# A copy of each tarball, refreshed only when a binary is newer: the targets
# are phony and re-tar every run, and a tar records mtimes, so depending on
# them directly would rebuild the root every time.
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
# The partition table per board, as --part <type>,<size>[,<source>] in table
# order. Partition 1 holds u-boot.img and the BOOT_FILES.
#
# The HDL's image is the front of a disk: one ext4 partition. Root and data
# partitions go behind it with fdisk.
PART_MB_hdl   ?= 64
PARTS_hdl     ?= ext4,$(PART_MB_hdl)M
BOOT_FILES_hdl = u-boot.env=$(BOXO)/u-boot-hdl.env \
		 boot/zImage=$(ZIMAGE) \
		 boot/initrd.gz=$(BOXO)/initrd.gz
BOOT_DEPS_hdl  = $(BOXO)/initrd.gz
CARD_ARGS_hdl ?=

# The USL-5P's image ends with its last partition, about 34 MB, so it fits
# any card. CARD_SECTORS_usl5p (`blockdev --getsz /dev/sdX`) pads it to the
# whole card for anyone who wants the rest zeroed.
#
# Layout is A/B: a FAT partition with U-Boot, its environment and the kernel
# (FAT because anything can write it, and the SPL's FAT reader is smaller
# than its ext4 one), then two partitions each holding the erofs root, raw.
# An update goes into the one not running and ${rootdev} in u-boot.env picks
# which boots. The rest of the card is left unallocated.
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

# Partition 1 may not start below LBA 128, inside the sectors the SPL's boot
# stub reads.
PART_START ?= 2048

# ------------------------------------------------- what the environment says
# U-Boot imports /u-boot.env from the boot partition at every start, so these
# are per card. On the USL-5P rootdev is partition 2 or 3; switching root is
# that one line. On the HDL, which boots the initrd, it is only used if a
# root partition is added behind the boot one.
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

# With HOSTNAME_MAC_<board> set, a box names itself <prefix>-<last three
# bytes of its MAC>, e.g. usl5p-650d8d, so one image serves every box. The
# MAC is the RTL8139's EEPROM; the SoC has no unique ID.
#
# U-Boot does not expand a variable inside another's value, so the
# environment carries @HOST@ and setargs replaces it with setexpr before
# composing the command line. Empty for a fixed HOSTNAME_<board>.
HOSTNAME_MAC_hdl   ?=
HOSTNAME_MAC_usl5p ?= usl5p
host_of     = $(if $(HOSTNAME_MAC_$(1)),@HOST@,$(HOSTNAME_$(1)))
host_longest = $(if $(HOSTNAME_MAC_$(1)),$(HOSTNAME_MAC_$(1))-000000,$(HOSTNAME_$(1)))

# The ROM's console speed; U-Boot and the kernel use the same.
CONSOLE ?= ttySC1,9600
CONSOLE_DEV = /dev/$(firstword $(subst $(comma), ,$(CONSOLE)))
comma = ,

# smolinit's arguments, after "--" on the kernel command line. securetty
# makes `su` on the serial console need no code.
RDARGS ?= smolinit.getty=$(CONSOLE_DEV) smolinit.hostname=$(1) \
	  smolinit.dhcpif=eth0 \
	  $(if $(SECURETTY),smolinit.securetty=$(CONSOLE_DEV)) \
	  $(if $(TELNETD),smolinit.minion=/sbin/telnetd) \
	  $(if $(BEACON_BROKER),smolinit.minion=/bin/beacon$(comma)$(BEACON_BROKER)$(comma)$(or $(BEACON_TOPIC),$(1)/beacon)) \
	  $(if $(SMOLWEBUI_DIR),$(WEBUI_MINIONS)) \
	  $(foreach m,$(MINIONS),smolinit.minion=$(m))

# telnetd. With SECURETTY, a root login over telnet asks for a one-off code
# printed on the secure console. Both cost command line characters; see
# CMDLINE_MAX.
TELNETD   ?= y
SECURETTY ?= y

# More programs smold starts at boot, one entry each: the program then its
# arguments, with commas for spaces (u-boot.env cannot carry quotes).
# boxes/usl5p.mk starts bridged here.
#
# smold has eight minion slots of sixteen arguments; telnetd, the beacon and
# the three web interface programs take five. A ninth is refused with "Too
# many minions" on the console.
MINIONS ?=

# The web interface's programs, started at boot when SMOLWEBUI_DIR is set.
# The broker first; the other two wait for it.
WEBUI_MINIONS ?= smolinit.minion=/bin/smolbus_broker \
		 smolinit.minion=/bin/smolwebui_server \
		 smolinit.minion=/bin/smolwebui_sysinfo

# smolmqtt's beacon publishes a small retained JSON document about the box
# once a minute. Set BEACON_BROKER to start it at boot. BEACON_TOPIC defaults
# to <hostname>/beacon.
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

# Kernel, both U-Boots, then the images; recursive so that -j does not run
# them at once.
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
# reads it.
#
# REPOS_BASE takes every entry from <base>/<name>.git instead of its url.
# LINUX_REFERENCE is an existing linux repository to borrow objects from.
# LINUX_CHECKOUT=no clones the kernel without checking a tree out, which is
# all the build needs (everything comes out by git archive); =yes checks one
# out. Left empty, a new clone gets a tree and an objects-only one stays so.
REPOS_BASE      ?=
LINUX_REFERENCE ?=
LINUX_CHECKOUT  ?=
REPOS = python3 -I tools/repos.py $(if $(REPOS_BASE),--base $(REPOS_BASE))

# Only touches trees under SRC that the build uses; a tree config.mk points
# elsewhere is checked by `make pins` but never moved.
# IMPORT_SHALLOW=yes fetches each pinned commit without its history (for CI).
# Not for clones you work in: it cuts their history off at the pin.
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

# Which locked commits are on the public repositories (asks GitHub).
public:
	$(Q)$(REPOS) public

# Which tree the build takes each manifest entry from. import clones only the
# ones that are under SRC; pins checks all of them.
TREES = u-boot=$(UBOOT_SRC) linux=$(KERNEL_SRC) smolutils=$(SMOLUTILS_DIR) \
	smolbus=$(if $(SMOLWEBUI_DIR),$(SMOLBUS_DIR)) \
	smolwebui=$(SMOLWEBUI_DIR) smolmqtt=$(SMOLMQTT_DIR) \
	nanopb=$(if $(SMOLMQTT_DIR),$(NANOPB_DIR)) \
	nolibc-extensions=$(NOLIBCEXTDIR) tarwak=$(TARWAK_DIR)

# Every tree the build uses against its pin. A tree on the wrong commit or
# with uncommitted changes stops the build; PINS=warn lets it go on. A tree
# set empty in config.mk is not built and not checked. For the kernel only
# the commits are checked, since only git archive reads it.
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

# All headers_install needs of the kernel's tree.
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

# Built in its own tree; only when TARWAK is that build's binary.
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
# Phony: U-Boot's own make knows whether it needs rebuilding. The image rules
# depend on the files it leaves behind.
uboot: $(addprefix uboot-,$(BOARDS))

# A rule per board: make does not apply pattern rules to phony targets.
define uboot_rule
.PHONY: uboot-$(1)
uboot-$(1): check
	$$(MAKE) -C $$(UBOOT_SRC) O=$$(call uboot_out,$(1)) \
		CROSS_COMPILE=$$(CROSS_COMPILE) $$(UBOOT_DEFCONFIG_$(1))
	$$(MAKE) -C $$(UBOOT_SRC) O=$$(call uboot_out,$(1)) \
		CROSS_COMPILE=$$(CROSS_COMPILE) -j$$(J)
	@# Sector 0 of the SPL is what the ROM jumps to; without the stub's
	@# signature the ROM returns to its own prompt.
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

# A copy of smolutils' tar, refreshed only when a binary or its layout is
# newer: its tar target is phony and a tar records mtimes, so depending on it
# directly would rebuild the root every run.
$(O)/rootfs.tar: smolutils | $(O)
	@if [ ! -f $@ ] || [ -n "$$(find $(SMOLUTILS_DIR) -maxdepth 1 \
		\( -name '*.$(SMOL_CPU).elf' -o -name 'rootfs.tarwak.json' \) \
		-newer $@ -print -quit)" ]; then \
		printf '  root:    %s from %s\n' $@ $(SMOLUTILS_TAR); \
		cp $(SMOLUTILS_TAR) $@; \
	fi

# A text file in the root saying what it was built from: the commit of every
# component and the sha256 of every file (tools/stamp.py). Empty for none.
STAMP ?= /etc/version

# The components it records, name=checkout; an empty directory drops out.
# Only what is in the root: the kernel and U-Boot report their own versions
# (/proc/version, U-Boot's banner).
STAMP_COMPONENTS = smolutils=$(abspath $(SMOLUTILS_DIR)) \
		   smolbus=$(abspath $(SMOLBUS_DIR)) \
		   smolwebui=$(abspath $(SMOLWEBUI_DIR)) \
		   smolmqtt=$(abspath $(SMOLMQTT_DIR)) \
		   nanopb=$(abspath $(NANOPB_DIR)) \
		   nolibc=$(abspath $(NOLIBCDIR)) \
		   nolibc-extensions=$(abspath $(NOLIBCEXTDIR)) \
		   tarwak=$(abspath $(TARWAK_DIR)) \
		   landiskfuntime=$(CURDIR)

# The root: smolutils' tar with the component tarballs, the stamp and
# ROOT_EXTRA appended, made into an erofs. Appending keeps what tarwak
# recorded (ownership, modes, file capabilities) without a privileged build;
# -P because the members are absolute.
# .lft-state holds this repository's commit, rewritten only when it changes,
# so a new commit rebuilds the root and its /etc/version.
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
	$(Q)for t in $(ROOT_TARS); do \
		printf '  root:    + %s\n' $$t; \
		tar -APf $(abspath $@).tar $$t || exit 1; \
	done
	@# After the component tarballs, so it hashes everything they put in.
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
	@# mkfs.erofs would pick a random UUID. Build once with a placeholder
	@# and use the hash of that image (not of the tar, which carries
	@# tarwak's run time).
	$(Q)mkfs.erofs $(EROFS_OPTS) -U 00000000-0000-0000-0000-000000000000 \
		--tar $@ $@.tar >/dev/null && \
	uuid=$$(sha256sum < $@ | sed -E 's/^(.{8})(.{4})(.{4})(.{4})(.{12}).*/\1-\2-\3-\4-\5/') && \
	mkfs.erofs $(EROFS_OPTS) -U $$uuid --tar $@ $@.tar >/dev/null
	$(Q)rm -f $@.tar
	@echo "  root:    $@, $$(stat -c %s $@) bytes"

# The HDL boots the root as a classic initrd.
$(BOXO)/initrd.gz: $(BOXO)/rootfs.erofs
	$(Q)gzip -9c $< > $@
	@echo "  initrd:  $@, $$(stat -c %s $@) bytes"

# ------------------------------------------------------------ environment
# One file per board, with comments for whoever edits it on the card.
#
# The kernel silently truncates a command line longer than COMMAND_LINE_SIZE;
# the minion at the end loses its arguments and smold gives up on it. U-Boot
# composes bootargs from rootdev, rootargs and rdargs, so that is the length
# checked here. 2048 because the pinned kernel has "sh: raise
# COMMAND_LINE_SIZE to 2048"; mainline's is 512.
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
# setrdargs are U-Boot's (include/configs/landisk.h), redefined to run sethost
# first; a second run finds no @HOST@. No regex backreferences, which do not
# survive env import: delete the first three bytes, then the colons.
define env_mac_host
	  echo "# The hostname is $(1)-<last three bytes of the MAC>: @HOST@ in"; \
	  echo "# rdargs is replaced at boot, before the command line is made."; \
	  printf '%s\n' 'sethost=setexpr hostsfx sub "^..:..:..:" "" $${ethaddr}; setexpr hostsfx gsub ":" "" $${hostsfx}; setexpr rdargs gsub @HOST@ $(1)-$${hostsfx}'; \
	  printf '%s\n' 'setargs=run sethost; setenv bootargs console=$${console} root=$${rootdev} $${rootargs} panic=10 $${othbootargs} $${rdargs}'; \
	  printf '%s\n' 'setrdargs=run sethost; setenv bootargs console=$${console} panic=10 $${othbootargs} $${rdargs}';
endef

# Kept, not deleted as intermediates, so the environment can be read.
.PRECIOUS: $(BOXO)/u-boot-%.env

# ------------------------------------------------------------------- images
# One rule for both boards.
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

# Left by U-Boot's own make; say how to get them rather than "no rule".
$(O)/uboot-%/u-boot.img $(O)/uboot-%/spl/u-boot-spl.bin:
	@echo "$@ is not built yet - run 'make uboot-$*' (or 'make world')"
	@exit 1

# The kernel, same.
$(ZIMAGE):
	@echo "$@ is not built yet - run 'make kernel' (or 'make world')"
	@exit 1

# ------------------------------------------------------------------ release
# A box's card, packaged so it can be traced back and rebuilt:
#
#   make release BOX=usl5p
#
# writes RELEASE_DIR/<box>-<landiskfuntime commit>/ with the image (gzip -n),
# a MANIFEST (every locked commit, the nolibc pin, the kernel's release and
# hash, U-Boot's hashes, SOURCE_DATE_EPOCH, the compiler, mkfs.erofs, the
# host) and SHA256SUMS. landiskfuntime has to be committed and clean;
# RELEASE_DIRTY=1 builds one anyway and says so in the name.
RELEASE_DIR   ?= $(O)/release
RELEASE_DIRTY ?=
# The MANIFEST lists which commits are public (asks GitHub); RELEASE_PUBLIC=no
# skips that.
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

# The build host, as recorded in BUILD-HOST.
host-info:
	@sh tools/hostinfo.sh

# ------------------------------------------------------------- repro-check
# Build a box's card twice from clean, in fresh output directories, and
# compare them byte for byte. The component trees under SRC are cleaned
# (git clean) before each build; trees elsewhere are left alone, and the
# check says so. The kernel is $(ZIMAGE), not rebuilt.
#
# On a difference it says which part of the card, and for the root which
# files (from each root's /etc/version).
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
# A smoke test without a board: QEMU's r2d has the same CPU, and the fake ROM
# in tools/qemu-ipl answers the trapa #0x3f services the SPL uses, so ROM ->
# SPL -> U-Boot runs. The r2d's IDE is not where the LANDISK's is, so U-Boot
# finds no disk and the kernel is never loaded.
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
# hostname included, for a made-up MAC (tools/qemucheck.py).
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
