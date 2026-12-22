#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Boot a card under QEMU and check what it would boot with: `make qemu-check`.

    qemucheck.py --qemu Q --fakeipl F --image I --env E --mac M --expect HOST

QEMU's r2d has the same CPU as a LANDISK and runs the fake ROM from
landisk/qemu-ipl, so it gets as far as U-Boot's prompt off the image: that
checks the SPL in sector 0 and the boot partition it reads u-boot.img from.
It cannot reach the card from U-Boot proper (r2d's IDE is not where the
LANDISK's is), so the card's own u-boot.env is fetched over QEMU's TFTP
instead, imported, and setargs run: the command line it prints is the one
the board would boot with, hostname and all. Exit 0 if that has
smolinit.hostname=HOST.

QEMU's serial input drops characters given a line at once, so everything is
typed a character at a time.
"""
import argparse
import os
import select
import shutil
import subprocess
import sys
import tempfile
import time


class Console:
    def __init__(self, argv):
        self.p = subprocess.Popen(argv, stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT)
        self.out = b""

    def read(self, until, timeout, since=0):
        """Read until `until` appears in what came after offset `since`."""
        end = time.time() + timeout
        while time.time() < end:
            r, _, _ = select.select([self.p.stdout], [], [], 0.2)
            if r:
                b = os.read(self.p.stdout.fileno(), 4096)
                if not b:
                    return False
                self.out += b
                if until and until in self.out[since:]:
                    return True
        return until is None

    def cmd(self, text, timeout=30):
        """Type a command; return what it printed, up to the next prompt."""
        mark = len(self.out)
        for ch in text.encode() + b"\r":
            self.p.stdin.write(bytes([ch]))
            self.p.stdin.flush()
            time.sleep(0.02)
            self.read(None, 0.01)
        # The echo of the command ends with the CR; the prompt that matters
        # is the one after what the command printed.
        start = self.out.find(b"\n", mark)
        self.read(b"=> ", timeout, since=start if start >= 0 else mark)
        return self.out[mark:].decode("latin-1")

    def close(self):
        self.p.kill()
        self.p.wait()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--qemu", required=True)
    ap.add_argument("--fakeipl", required=True)
    ap.add_argument("--image", required=True)
    ap.add_argument("--env", required=True)
    ap.add_argument("--mac", default="00:a0:b0:12:34:56")
    ap.add_argument("--expect", required=True, help="the hostname it must get")
    a = ap.parse_args()

    with tempfile.TemporaryDirectory() as d:
        flash = os.path.join(d, "flash.img")
        with open(flash, "wb") as f:
            f.truncate(16 << 20)
            f.seek(0)
            f.write(open(a.fakeipl, "rb").read())
        tftp = os.path.join(d, "tftp")
        os.makedirs(tftp)
        shutil.copyfile(a.env, os.path.join(tftp, "u-boot.env"))

        c = Console([a.qemu, "-M", "r2d", "-nographic",
                     "-drive", f"if=pflash,format=raw,file={flash}",
                     "-drive", f"if=ide,format=raw,file={a.image},snapshot=on",
                     "-netdev", f"user,id=n0,tftp={tftp}",
                     "-device", f"rtl8139,netdev=n0,mac={a.mac},romfile=",
                     "-serial", "null", "-serial", "stdio", "-monitor", "none"])
        try:
            if not c.read(b"=> ", 120):
                c.p.stdin.write(b"\r")
                c.p.stdin.flush()
                if not c.read(b"=> ", 30):
                    sys.stdout.write(c.out.decode("latin-1"))
                    sys.exit("qemu-check: no U-Boot prompt")
            boot = c.out.decode("latin-1")
            for want in ("U-Boot SPL", "Trying to boot from LANDISK ROM disk",
                         "Model: "):
                if want not in boot:
                    sys.stdout.write(boot)
                    sys.exit(f"qemu-check: never saw '{want}'")
            model = boot.split("Model: ", 1)[1].splitlines()[0].strip()
            print(f"  qemu:    ROM -> SPL -> U-Boot off the card ({model})")
            c.cmd("setenv ipaddr 10.0.2.15; setenv serverip 10.0.2.2")
            got = c.cmd("tftpboot 0x8c400000 u-boot.env")
            if "Bytes transferred" not in got:
                sys.stdout.write(got)
                sys.exit("qemu-check: could not fetch u-boot.env over TFTP")
            c.cmd("env import -t 0x8c400000 ${filesize}")
            c.cmd("run setargs")
            args = c.cmd("printenv bootargs")
        finally:
            c.close()

    line = next((l for l in args.splitlines() if l.startswith("bootargs=")), "")
    print(f"  qemu:    with MAC {a.mac} the card boots:")
    print("           " + line[len("bootargs="):])
    want = f"smolinit.hostname={a.expect}"
    if want + " " not in line + " ":
        sys.exit(f"qemu-check: expected {want}")
    print(f"  qemu:    hostname {a.expect}, as expected")


if __name__ == "__main__":
    main()
