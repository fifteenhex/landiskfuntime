/* SPDX-License-Identifier: GPL-2.0 */
/*
 * Fake SH-IPL+g for QEMU r2d: BIOS services over trapa #0x3f and
 * "load sector 0 to 0x8c200000 and jump" boot, mirroring I-O DATA's
 * loader/sh-ipl-g/021217 (main.c boot(), handle_bios_call()).
 *
 * Hardware here is QEMU's: SCIF at 0xffe80000 and the r2d mmio-ide
 * (registers at 0xb4001000 + 2*n, alt status at 0xb400080c).
 */

typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;

#define SCIF_BASE	0xffe80000
#define SCSMR		(*(volatile u16 *)(SCIF_BASE + 0x00))
#define SCBRR		(*(volatile u8  *)(SCIF_BASE + 0x04))
#define SCSCR		(*(volatile u16 *)(SCIF_BASE + 0x08))
#define SCFTDR		(*(volatile u8  *)(SCIF_BASE + 0x0c))
#define SCFSR		(*(volatile u16 *)(SCIF_BASE + 0x10))
#define SCFRDR		(*(volatile u8  *)(SCIF_BASE + 0x14))
#define SCFCR		(*(volatile u16 *)(SCIF_BASE + 0x18))
#define SCFDR		(*(volatile u16 *)(SCIF_BASE + 0x1c))
#define SCFSR_TDFE	0x0020
#define SCFSR_TEND	0x0040
#define SCFSR_RDF	0x0002
#define SCFSR_DR	0x0001

#define IDE_BASE	0xb4001000
#define IDE_REG(n)	(*(volatile u8 *)(IDE_BASE + 2 * (n)))
#define IDE_DATA	(*(volatile u16 *)(IDE_BASE))
#define IDE_ALTSTAT	(*(volatile u8 *)0xb400080c)
#define IDE_BSY		0x80
#define IDE_DRDY	0x40
#define IDE_DRQ		0x08
#define IDE_ERR		0x01

#define RAM_BOOT	0x8c200000
#define MEMORY_SIZE	0x04000000

u32 bios_regs[8];
u32 saved_r15;

static void putc(char c)
{
	while (!(SCFSR & SCFSR_TDFE))
		;
	SCFTDR = c;
	SCFSR &= ~(SCFSR_TDFE | SCFSR_TEND);
}

static void puts(const char *s)
{
	while (*s) {
		if (*s == '\n')
			putc('\r');
		putc(*s++);
	}
}

static void puthex(u32 v)
{
	int i;

	for (i = 28; i >= 0; i -= 4)
		putc("0123456789abcdef"[(v >> i) & 0xf]);
}

static void serial_init(void)
{
	SCSCR = 0;
	SCFCR = 0x06;		/* reset FIFOs */
	SCSMR = 0;
	SCBRR = 0x81;		/* QEMU does not care */
	SCFCR = 0;
	SCSCR = 0x30;		/* TE | RE */
}

static int getc_timeout(int ticks)
{
	volatile int n = ticks * 100000;

	while (n-- > 0) {
		if (SCFSR & (SCFSR_RDF | SCFSR_DR)) {
			u8 c = SCFRDR;

			SCFSR &= ~(SCFSR_RDF | SCFSR_DR);
			return c;
		}
	}
	return -1;
}

static int ide_wait(u8 mask, u8 want)
{
	int i;

	for (i = 0; i < 1000000; i++) {
		u8 s = IDE_REG(7);

		if ((s & IDE_BSY) == 0 && (s & mask) == want)
			return s;
		if (s & IDE_ERR)
			return -1;
	}
	return -1;
}

/* READ SECTORS, LBA28, PIO, count 1..256 (0 means 256) */
static int ide_read_sectors(int dev, u32 lba, u16 *buf, int count)
{
	int s, w;

	if (count < 1 || count > 256)
		return -1;
	if (ide_wait(0, 0) < 0)
		return -1;
	IDE_REG(6) = 0xe0 | ((dev & 1) << 4) | ((lba >> 24) & 0x0f);
	IDE_REG(2) = count & 0xff;
	IDE_REG(3) = lba & 0xff;
	IDE_REG(4) = (lba >> 8) & 0xff;
	IDE_REG(5) = (lba >> 16) & 0xff;
	IDE_REG(7) = 0x20;
	for (s = 0; s < count; s++) {
		if (ide_wait(IDE_DRQ, IDE_DRQ) < 0)
			return -1;
		for (w = 0; w < 256; w++)
			*buf++ = IDE_DATA;
	}
	return 0;
}

void ipl_hang(int why)
{
	puts("\nfake IPL: unexpected exception ");
	puthex(why);
	puts("\n");
	while (1)
		;
}

/* called from the VBR+0x100 handler; regs[0]=r0 func, regs[1..4]=r4..r7 */
void ipl_exception(u32 expevt, u32 trano, u32 *regs)
{
	int ret = -1;

	if (expevt != 0x160) {
		puts("\nfake IPL: exception EXPEVT=");
		puthex(expevt);
		puts("\n");
		while (1)
			;
	}
	if (trano != 0x3f) {
		puts("\nfake IPL: unknown trapa\n");
		while (1)
			;
	}

	switch (regs[0]) {
	case 0: {			/* serial output, r4 buf, r5 len */
		const char *p = (const char *)regs[1];
		u32 n = regs[2];

		while (n--) {
			if (*p == '\n')
				putc('\r');
			putc(*p++);
		}
		ret = 0;
		break;
	}
	case 1:				/* serial input with timeout */
		ret = getc_timeout(regs[1] ? regs[1] : 1);
		break;
	case 2:				/* read sectors */
		ret = ide_read_sectors(regs[1], regs[2], (u16 *)regs[3],
				       regs[4]);
		break;
	case 3:				/* feature: SolutionEngine, SCIF */
		ret = (3 << 8) | 1;
		break;
	case 4:
		ret = MEMORY_SIZE;
		break;
	case 6:				/* cache control: nothing to do in QEMU */
		ret = 0;
		break;
	case 11:			/* shutdown/reboot: back to reset vector */
		puts("\nfake IPL: reboot\n");
		((void (*)(void))0xa0000000)();
		break;
	case 12:			/* RTC/tick */
		ret = 0;
		break;
	case 13:			/* hd_reset */
		ret = 0;
		break;
	case 31:
		putc(regs[1] & 0xff);
		ret = 0;
		break;
	case 32:
		puts((const char *)regs[1]);
		ret = 0;
		break;
	default:
		ret = -1;
		break;
	}
	regs[0] = ret;
}

/*
 * Real SDRAM is not zero after power up and still holds whatever the ROM,
 * sh-lilo or a previous U-Boot left behind.  QEMU gives zeroed RAM, which
 * hides bugs that depend on uninitialised memory, so fill everything the
 * IPL does not use itself with a non-zero pattern first.
 */
static void dirty_ram(void)
{
	volatile u32 *p = (volatile u32 *)0x8c001000;
	volatile u32 *end = (volatile u32 *)0x90000000;
	u32 x = 0x12345678;

	while (p < end) {
		x = x * 1664525 + 1013904223;
		*p++ = x;
	}
}

void ipl_main(void)
{
	serial_init();
	puts("\nSH IPL+g look-alike for QEMU r2d (LANDISK SPL test harness)\n");
	puts("Filling RAM with garbage... ");
	dirty_ram();
	puts("done\n");
	puts("Reading MBR to 0x8c200000... ");
	if (ide_read_sectors(0, 0, (u16 *)RAM_BOOT, 1) < 0) {
		puts("MBR read error\n");
		while (1)
			;
	}
	puts("ok, booting\n");
	((void (*)(void))RAM_BOOT)();
	puts("boot sector returned\n");
	while (1)
		;
}
