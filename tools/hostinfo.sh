#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# The build host, as far as a card depends on it: the OS release and the
# version of every host tool the build runs. `make release` puts this in
# each release's MANIFEST, and BUILD-HOST in the repository is what it said
# on the last host known to build every card. The cross compiler is not
# here: it is pinned by the Makefile and fetched by `make toolchain`.
#
# Debian package names; on Debian each is reported by its package version,
# anywhere else by the program's own --version.
PKGS="make:make git:git curl:curl gzip:gzip python3:python3 \
python3-dev:python3-config bc:bc bison:bison flex:flex libssl-dev:openssl \
device-tree-compiler:dtc swig:swig uuid-dev: erofs-utils:mkfs.erofs \
e2fsprogs:mke2fs meson:meson ninja-build:ninja gcc:gcc \
qemu-system-misc:qemu-system-sh4"

if [ -r /etc/os-release ]; then
	. /etc/os-release
	echo "os                    ${PRETTY_NAME:-$NAME}"
fi
echo "kernel                $(uname -srm)"
for p in $PKGS; do
	pkg=${p%%:*} prog=${p#*:}
	v=
	if command -v dpkg-query >/dev/null 2>&1; then
		v=$(dpkg-query -W -f='${Version}' "$pkg" 2>/dev/null || \
		    dpkg-query -W -f='${Version}' "$pkg:amd64" 2>/dev/null)
	fi
	if [ -z "$v" ] && [ -n "$prog" ] && command -v "$prog" >/dev/null 2>&1; then
		v=$("$prog" --version 2>&1 | head -1)
	fi
	printf '%-22s%s\n' "$pkg" "${v:-not found}"
done
