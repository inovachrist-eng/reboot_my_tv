/*
 * TV98 (Allwinner H616) — Stage-2 ARM32 Trampoline Entry
 *
 * Appele par U-Boot stock 2018.05 via :
 *   sunxi_flash read 50000000 empty; go 50000000
 *
 * ABI :
 *   - Recoit argc (r0), argv (r1) depuis do_go_exec (0x4A007118)
 *   - Sauvegarde r4-r12, lr : peut retourner proprement a U-Boot stock
 *     (ex: bypass Android via RTC GPR5, ou erreur CRC) pour que bootcmd
 *     enchaine sur Android stock sans aucun brick.
 *   - Sinon : copie Image -> 0x40080000, DTB -> 0x44000000, nettoie caches/MMU
 *     et appelle BL31 SMC 0x8000FF04 (ARM_SVC_RUNNSOS) pour basculer en AArch64.
 */

    .syntax unified
    .arch armv7-a
    .arch_extension sec
    .arm

    .section .text.start, "ax"
    .global _start
_start:
    push    {r4-r12, lr}

    /* Calculer l'adresse de base reelle (position-independent) + passer lr pour reloc_off */
    adr     r0, _start
    mov     r1, lr
    bl      trampoline_main

    /* Si trampoline_main retourne (bypass Android ou erreur), rendre la main a U-Boot */
    pop     {r4-r12, pc}

/*
 * void jump_aarch64_via_bl31(uint32_t kernel_addr, uint32_t dtb_addr)
 *
 * Desactive IRQ/FIQ, coupe D-cache puis nettoie/invalide L1+L2 sans aucun
 * acces memoire et sans ecraser r6/r8, coupe MMU/I-cache/BPU, invalide
 * I-cache/BPU/TLB, puis appelle BL31 SMC 0x8000FF04 (ARM_SVC_RUNNSOS).
 */
    .global jump_aarch64_via_bl31
jump_aarch64_via_bl31:
    /* Sauvegarde (cache encore actif -> sera nettoye par flush_dcache_all) pour pouvoir
       RETOURNER a l'appelant si BL31 refuse le saut (r0 = code retour du SMC). */
    push    {r4-r11, lr}
    cpsid   aif

    /* Sauvegarder kernel_addr et dtb_addr dans r6/r8 (jamais modifies par flush_dcache_all) */
    mov     r6, r0              /* r6 = kernel_addr (0x40200000) */
    mov     r8, r1              /* r8 = dtb_addr    (0x44000000) */

    /* 1. Desactiver D-cache (SCTLR.C = 0) AVANT le clean+invalidate */
    mrc     p15, 0, r0, c1, c0, 0
    bic     r0, r0, #(1 << 2)   /* C  : D-cache off */
    mcr     p15, 0, r0, c1, c0, 0
    dsb     sy
    isb

    /* 2. Nettoyer et invalider tout le D-Cache (L1 + L2) par set/way */
    bl      flush_dcache_all

    /* 3. Desactiver MMU, Branch Prediction et I-cache dans SCTLR */
    mrc     p15, 0, r0, c1, c0, 0
    bic     r0, r0, #(1 << 0)   /* M  : MMU off */
    bic     r0, r0, #(1 << 11)  /* Z  : Branch prediction off */
    bic     r0, r0, #(1 << 12)  /* I  : I-cache off */
    mcr     p15, 0, r0, c1, c0, 0
    dsb     sy
    isb

    /* 4. Invalider I-cache, Branch Predictor et TLB */
    mov     r0, #0
    mcr     p15, 0, r0, c7, c5, 0   /* ICIALLU */
    mcr     p15, 0, r0, c7, c5, 6   /* BPIALL */
    mcr     p15, 0, r0, c8, c7, 0   /* TLBIALL */
    dsb     sy
    isb

    /* 5. Appel BL31 ARM_SVC_RUNNSOS (0x8000FF04) -> passage en AArch64 */
    movw    r0, #0xFF04
    movt    r0, #0x8000         /* r0 = 0x8000FF04 */
    mov     r1, r6              /* r1 = kernel_addr (preserve dans r6) */
    mov     r2, r8              /* r2 = dtb_addr    (preserve dans r8) */
    mov     r3, #1              /* r3 = 1 (AArch64) */
    smc     #0

    /* Si BL31 rend la main : renvoyer r0 (code de retour du SMC) a trampoline_main pour log */
    pop     {r4-r11, pc}

/*
 * Routine ARMv7 clean+invalidate de tous les niveaux de D-Cache (CLIDR/CCSIDR).
 * Registres utilises : r0-r5, r7, r9-r11 (ZERO acces memoire, preserve r6 et r8).
 */
flush_dcache_all:
    dmb     sy
    mrc     p15, 1, r0, c0, c0, 1   /* Read CLIDR */
    ands    r3, r0, #0x07000000
    mov     r3, r3, lsr #23         /* Total cache levels * 2 */
    beq     finished
    mov     r10, #0                 /* Start at cache level 0 */
loop1:
    add     r2, r10, r10, lsr #1
    mov     r1, r0, lsr r2
    and     r1, r1, #7
    cmp     r1, #2
    blt     skip
    mcr     p15, 2, r10, c0, c0, 0  /* Select current cache level in CSSELR */
    isb
    mrc     p15, 1, r1, c0, c0, 0   /* Read CCSIDR */
    and     r2, r1, #7
    add     r2, r2, #4              /* Line length shift */
    movw    r4, #0x3FF
    ands    r4, r4, r1, lsr #3      /* Max way number */
    clz     r5, r4                  /* Bit position of way size increment */
    movw    r7, #0x7FFF
    ands    r7, r7, r1, lsr #13     /* Max set number */
loop2:
    mov     r9, r4
loop3:
    orr     r11, r10, r9, lsl r5
    orr     r11, r11, r7, lsl r2
    mcr     p15, 0, r11, c7, c14, 2 /* DCCISW */
    subs    r9, r9, #1
    bge     loop3
    subs    r7, r7, #1
    bge     loop2
skip:
    add     r10, r10, #2
    cmp     r3, r10
    bgt     loop1
finished:
    mov     r10, #0
    mcr     p15, 2, r10, c0, c0, 0
    dsb     sy
    isb
    bx      lr
