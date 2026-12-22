/* SPDX-License-Identifier: GPL-2.0 */
OUTPUT_FORMAT("elf32-sh-linux")
OUTPUT_ARCH(sh)
ENTRY(_start)

SECTIONS
{
	.text.entry  0x80000000 : { KEEP(*(.text.entry)) }
	.text.vec100 0x80000100 : { KEEP(*(.text.vec100)) }
	.text.vec400 0x80000400 : { KEEP(*(.text.vec400)) }
	.text.vec600 0x80000600 : { KEEP(*(.text.vec600)) }
	.text   0x80000800 : { *(.text*) }
	.rodata : { *(.rodata*) }
	.data   : { *(.data*) }
	__bss_start = 0x8c000000;
	.bss 0x8c000000 (NOLOAD) : { *(.bss*) *(COMMON) }
	__bss_end = ALIGN(4);
}
ASSERT(SIZEOF(.data) == 0, "no initialised data allowed (it would live in ROM)")
