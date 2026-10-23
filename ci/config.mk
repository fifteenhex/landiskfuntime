# SPDX-License-Identifier: GPL-2.0
#
# The configuration the CI workflow builds with (.github/workflows/cards.yml
# copies this to config.mk). A committed file rather than a heredoc in the
# workflow, so that the two ways of building these images - a workstation and a
# runner - are configured by the same kind of thing, and so that a change to it
# shows up in a diff.
#
# Every path is relative to this tree, because actions/checkout cannot put a
# repository outside the workspace: the runner checks everything out side by
# side, which is the layout the Makefile's own ../<name> defaults expect.

# Debian's sh4 cross compiler.
CROSS_COMPILE = sh4-linux-gnu-

# What the kernel job built and left behind, unpacked beside this tree: the
# kernel to put on the card, the UAPI headers smolutils is compiled against,
# and nolibc, which is part of the kernel's own tools rather than of its build.
# KERNEL_SRC points at the same directory because `make check` wants it to
# exist; nothing in this job builds a kernel.
KERNEL_SRC = ../kernel
ZIMAGE     = ../kernel/zImage
UAPIDIR    = ../kernel/uapi/include
NOLIBCDIR  = ../kernel/nolibc

UBOOT_SRC     = ../u-boot
SMOLUTILS_DIR = ../smolutils
NOLIBCEXTDIR  = ../nolibc-extensions
TARWAK        = ../tarwak/build/tarwak

# The 64 MB card a stock USL-5P ships with. A runner has no card to measure, so
# this is the size the image it produces is for; anyone writing it to a
# different card rebuilds with their own number.
CARD_SECTORS_usl5p = 125184
