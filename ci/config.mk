# SPDX-License-Identifier: GPL-2.0
#
# The configuration the CI workflow builds with (.github/workflows/cards.yml
# copies it to config.mk). Everything else is the Makefile's default.
# The kernel's exported tree and objects are temporary, so they go outside
# the cached output.
KERNEL_TREE = /tmp/lft-linux-src
KERNEL_OUT  = /tmp/lft-kernel
