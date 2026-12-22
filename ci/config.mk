# SPDX-License-Identifier: GPL-2.0
#
# The configuration the CI workflow builds with (.github/workflows/cards.yml
# copies this to config.mk). Everything else is the Makefile's default: the
# pinned toolchain in toolchain/, the trees in src/, the output in out/.
#
# A runner has room, but the kernel's exported tree and objects are
# temporary, so they go outside the cached output.
KERNEL_TREE = /tmp/lft-linux-src
KERNEL_OUT  = /tmp/lft-kernel
