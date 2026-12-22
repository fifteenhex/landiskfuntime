/* SPDX-License-Identifier: GPL-2.0 */
/*
 * Minimal SH-IPL+g look-alike for QEMU's r2d machine, used to exercise
 * the LANDISK U-Boot SPL boot-sector contract without hardware.
 *
 * Lives in the r2d flash (physical 0, P1 0x80000000), VBR = 0x80000000.
 * Provides the trapa #0x3f BIOS services the real IPL has (see
 * landisk-uboot-research.md section 2.2) and boots sector 0 of the IDE
 * drive at 0x8c200000.
 */
	.section .text.entry, "ax"
	.global	_start
_start:
	/* MD=1, RB=0, BL=1, IMASK=0xf while we set things up */
	mov.l	.Lsr_init, r0
	ldc	r0, sr
	mov.l	.Lvbr, r0
	ldc	r0, vbr
	/* BSC: BCR1/BCR2 so U-Boot's SH7751 PCI driver is happy */
	mov.l	.Lbcr1_a, r1
	mov.l	.Lbcr1_d, r0
	mov.l	r0, @r1
	mov.l	.Lbcr2_a, r1
	mov.l	.Lbcr2_d, r0
	mov.w	r0, @r1
	/* clear bss */
	mov.l	.Lbss_start, r1
	mov.l	.Lbss_end, r2
	mov	#0, r0
1:	cmp/hs	r2, r1
	bt	2f
	mov.l	r0, @r1
	add	#4, r1
	bra	1b
	 nop
2:	mov.l	.Lstack, r15
	/* BL=0 now so trapa works */
	mov.l	.Lsr_run, r0
	ldc	r0, sr
	mov.l	.Lmain, r0
	jsr	@r0
	 nop
3:	bra	3b
	 nop

	.align	2
.Lsr_init:	.long	0x500000f0
.Lsr_run:	.long	0x400000f0
.Lvbr:		.long	0x80000000
.Lbcr1_a:	.long	0xff800000
.Lbcr1_d:	.long	0x8000c009
.Lbcr2_a:	.long	0xff800004
.Lbcr2_d:	.long	0x0000a9e8
.Lbss_start:	.long	__bss_start
.Lbss_end:	.long	__bss_end
.Lstack:	.long	0x8c001000
.Lmain:		.long	ipl_main

/* VBR + 0x100: general exceptions.  Only TRAPA is expected. */
	.section .text.vec100, "ax"
	.global	general_exception
general_exception:
	/* bank 1 is active: r0-r7 are scratch, r8-r15 are the caller's */
	mov.l	.Lsaved_r15, r0
	mov.l	r15, @r0
	mov.l	.Lexc_stack, r15
	sts.l	pr, @-r15
	sts.l	macl, @-r15
	sts.l	mach, @-r15
	/* collect the caller's r0, r4..r7 from bank 0 */
	mov.l	.Lregs, r1
	stc	r0_bank, r0
	mov.l	r0, @(0, r1)
	stc	r4_bank, r0
	mov.l	r0, @(4, r1)
	stc	r5_bank, r0
	mov.l	r0, @(8, r1)
	stc	r6_bank, r0
	mov.l	r0, @(12, r1)
	stc	r7_bank, r0
	mov.l	r0, @(16, r1)
	/* EXPEVT and TRA for the C handler */
	mov.l	.Lexpevt, r0
	mov.l	@r0, r4
	mov.l	.Ltra, r0
	mov.l	@r0, r5
	shlr2	r5
	mov	r1, r6
	mov.l	.Lhandler, r0
	jsr	@r0
	 nop
	/* result back into the caller's r0 */
	mov.l	.Lregs, r1
	mov.l	@(0, r1), r0
	ldc	r0, r0_bank
	lds.l	@r15+, mach
	lds.l	@r15+, macl
	lds.l	@r15+, pr
	mov.l	.Lsaved_r15, r0
	mov.l	@r0, r15
	rte
	 nop

	.align	2
.Lsaved_r15:	.long	saved_r15
.Lexc_stack:	.long	0x8c000f00
.Lregs:		.long	bios_regs
.Lexpevt:	.long	0xff000024
.Ltra:		.long	0xff000020
.Lhandler:	.long	ipl_exception

/* VBR + 0x400: TLB miss, VBR + 0x600: interrupts.  Should not happen. */
	.section .text.vec400, "ax"
	.global	tlb_miss
tlb_miss:
	mov	#1, r4
	mov.l	.Lhang, r0
	jmp	@r0
	 nop
	.align	2
.Lhang:		.long	ipl_hang

	.section .text.vec600, "ax"
	.global	interrupt_vec
interrupt_vec:
	mov	#2, r4
	mov.l	.Lhang2, r0
	jmp	@r0
	 nop
	.align	2
.Lhang2:	.long	ipl_hang
