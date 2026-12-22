# SPDX-License-Identifier: GPL-2.0
#
# Fake SH-IPL+g for QEMU r2d: the ROM that `make qemu-check` boots a card
# through. landiskfuntime's Makefile builds it with the pinned toolchain:
#   make -C tools/qemu-ipl CROSS_COMPILE=... OUT=<dir>
CROSS_COMPILE ?= sh4-linux-
OUT ?= .
CC	= $(CROSS_COMPILE)gcc
LD	= $(CROSS_COMPILE)ld
OBJCOPY	= $(CROSS_COMPILE)objcopy
CFLAGS	= -m4-nofpu -ml -Os -Wall -ffreestanding -nostdlib -fno-builtin \
	  -fno-pic -fno-common -ffixed-r13 -fno-stack-protector
AFLAGS	= -m4-nofpu -ml

all: $(OUT)/fakeipl.bin

$(OUT)/entry.o: entry.S
	$(CC) $(AFLAGS) -c -o $@ $<
$(OUT)/main.o: main.c
	$(CC) $(CFLAGS) -c -o $@ $<
$(OUT)/fakeipl.elf: $(OUT)/entry.o $(OUT)/main.o ipl.lds
	$(LD) -EL -z noexecstack -T ipl.lds -o $@ $(OUT)/entry.o $(OUT)/main.o
$(OUT)/fakeipl.bin: $(OUT)/fakeipl.elf
	$(OBJCOPY) -O binary -j .text.entry -j .text.vec100 -j .text.vec400 \
		-j .text.vec600 -j .text -j .rodata $< $@

clean:
	rm -f $(OUT)/*.o $(OUT)/fakeipl.elf $(OUT)/fakeipl.bin
