/*
 * TV98 (Allwinner H616) — Stage-2 ARM32 Trampoline Logic (v3 : logs visibles)
 *
 * Journal en 3 endroits (le seul qui marche sans cable serie est l'ecran TV) :
 *   - UART0 (0x05000000, deja initialise par U-Boot)
 *   - ecran HDMI via le framebuffer de U-Boot (0xBBF26AC0, 1280x720 ARGB8888),
 *     texte 16x32 sous une barre de progression coloree
 *   - pause de ~20 s avant de rendre la main a Android quand ca echoue
 *
 * Flux : bypass RTC GPR5 -> en-tete TV98STG2 -> CRC32 -> copie Image/DTB
 *        -> verification de la copie -> SMC BL31 0x8000FF04 (AArch64).
 */

#include <stdint.h>
#include "font8x16.h"

#define UART0_BASE          0x05000000U
#define UART0_THR           (*(volatile uint32_t *)(UART0_BASE + 0x00U))
#define UART0_LSR           (*(volatile uint32_t *)(UART0_BASE + 0x14U))
#define UART_LSR_THRE       (1U << 5)

#define RTC_GPR5            (*(volatile uint32_t *)(0x07090114U))
#define BYPASS_MAGIC        0x54563938U  /* "TV98" */

/* Linux 6.12 AArch64 (text_offset=0) : alignement 2 Mio obligatoire */
#define KERNEL_LOAD_ADDR    0x40200000U
#define DTB_LOAD_ADDR       0x44000000U

#define FB_BASE_ADDR        0xBBF26AC0U
#define FB_WIDTH            1280U
#define FB_HEIGHT           720U
#define FB_STRIDE_PX        1280U
#define FB_BAR_HEIGHT       16U
#define TXT_SCALE           2U
#define TXT_X0              16U
#define TXT_Y0              40U
#define TXT_COLS            ((FB_WIDTH - 2U * TXT_X0) / (8U * TXT_SCALE))
#define TXT_ROWS            ((FB_HEIGHT - TXT_Y0 - 8U) / (16U * TXT_SCALE))

#define STAGE2_HEADER_OFF   0x2000U
#define STAGE2_MAGIC_0      0x38395654U  /* "TV98" LE */
#define STAGE2_MAGIC_1      0x32475453U  /* "STG2" LE */
#define MAX_KERNEL_SIZE     (15U * 1024U * 1024U)
#define MAX_DTB_SIZE        (512U * 1024U)

/* Zone RAM libre hors stage2 (0x50000000..0x50F80000) pour journal eMMC */
#define LOG_SCRATCH_ADDR    0x51000000U
#define LOG_SCRATCH_BYTES   8192U
#define EMPTY_START_LBA     6792192U
#define EMPTY_SIZE_SECTORS  31744U
#define EMPTY_LOG_REL_LBA   24576U  /* +12 MiB dans partition 'empty' */

struct stage2_header {
    uint32_t magic0;
    uint32_t magic1;
    uint32_t version;
    uint32_t flags;
    uint32_t kernel_off;
    uint32_t kernel_size;
    uint32_t dtb_off;
    uint32_t dtb_size;
    uint32_t payload_crc32;
    uint32_t reserved[7];
};

extern uint32_t jump_aarch64_via_bl31(uint32_t kernel_addr, uint32_t dtb_addr);

static uint32_t cur_col;
static uint32_t cur_row;
static uint32_t log_len;
static uint32_t g_uboot_lr;

/* ------------------------------------------------------------------ UART */
static void uart_putc(char c)
{
    uint32_t timeout = 100000U;
    while (((UART0_LSR & UART_LSR_THRE) == 0U) && (timeout > 0U)) {
        timeout--;
    }
    UART0_THR = (uint32_t)(unsigned char)c;
}

/* ----------------------------------------------------------- Framebuffer */
static volatile uint32_t *fb_ptr(void)
{
    return (volatile uint32_t *)(uintptr_t)FB_BASE_ADDR;
}

/* Nettoie le D-cache (par adresse) sur les lignes y0..y1 pour que l'ecran voie les pixels */
static void fb_clean(uint32_t y0, uint32_t y1)
{
    uintptr_t a = (uintptr_t)FB_BASE_ADDR + (uintptr_t)y0 * FB_STRIDE_PX * 4U;
    uintptr_t end = (uintptr_t)FB_BASE_ADDR + (uintptr_t)y1 * FB_STRIDE_PX * 4U;
    a &= ~(uintptr_t)63U;
    for (; a < end; a += 64U) {
        __asm__ volatile("mcr p15, 0, %0, c7, c10, 1" : : "r"(a) : "memory");
    }
    __asm__ volatile("dsb sy" : : : "memory");
}

static void fb_status_bar(uint32_t width_px, uint32_t argb)
{
    volatile uint32_t *fb = fb_ptr();
    if (width_px > FB_WIDTH) {
        width_px = FB_WIDTH;
    }
    for (uint32_t y = 0U; y < FB_BAR_HEIGHT; y++) {
        for (uint32_t x = 0U; x < FB_WIDTH; x++) {
            fb[y * FB_STRIDE_PX + x] = (x < width_px) ? argb : 0xFF202020U;
        }
    }
    fb_clean(0U, FB_BAR_HEIGHT);
}

static void txt_clear(void)
{
    volatile uint32_t *fb = fb_ptr();
    for (uint32_t y = FB_BAR_HEIGHT; y < FB_HEIGHT; y++) {
        for (uint32_t x = 0U; x < FB_WIDTH; x++) {
            fb[y * FB_STRIDE_PX + x] = 0xFF000000U;
        }
    }
    fb_clean(FB_BAR_HEIGHT, FB_HEIGHT);
    cur_col = 0U;
    cur_row = 0U;
}

static void txt_glyph(char c, uint32_t col, uint32_t row, uint32_t fg)
{
    volatile uint32_t *fb = fb_ptr();
    uint32_t idx = ((unsigned char)c >= 32U && (unsigned char)c <= 126U) ? (uint32_t)((unsigned char)c - 32U) : 0U;
    uint32_t px = TXT_X0 + col * 8U * TXT_SCALE;
    uint32_t py = TXT_Y0 + row * 16U * TXT_SCALE;
    for (uint32_t gy = 0U; gy < 16U; gy++) {
        uint8_t bits = font8x16[idx][gy];
        for (uint32_t sy = 0U; sy < TXT_SCALE; sy++) {
            uint32_t y = py + gy * TXT_SCALE + sy;
            for (uint32_t gx = 0U; gx < 8U; gx++) {
                uint32_t on = (bits & (0x80U >> gx)) ? 1U : 0U;
                for (uint32_t sx = 0U; sx < TXT_SCALE; sx++) {
                    fb[y * FB_STRIDE_PX + px + gx * TXT_SCALE + sx] = on ? fg : 0xFF000000U;
                }
            }
        }
    }
    fb_clean(py, py + 16U * TXT_SCALE);
}

static void txt_putc(char c, uint32_t fg)
{
    if (c == '\r') {
        return;
    }
    if (c == '\n') {
        cur_col = 0U;
        cur_row++;
    } else {
        if (cur_col >= TXT_COLS) {
            cur_col = 0U;
            cur_row++;
        }
        if (cur_row >= TXT_ROWS) {
            txt_clear();
        }
        txt_glyph(c, cur_col, cur_row, fg);
        cur_col++;
    }
    if (cur_row >= TXT_ROWS) {
        txt_clear();
    }
}

/* Sortie commune UART + ecran */
static uint32_t cur_fg = 0xFFFFFFFFU;

static void out_putc(char c)
{
    if (c == '\n') {
        uart_putc('\r');
    }
    uart_putc(c);
    txt_putc(c, cur_fg);
    if (log_len < (LOG_SCRATCH_BYTES - 1U)) {
        volatile char *lbuf = (volatile char *)(uintptr_t)LOG_SCRATCH_ADDR;
        lbuf[log_len++] = c;
        lbuf[log_len] = '\0';
    }
}

static void out_puts(const char *s)
{
    while (*s != '\0') {
        out_putc(*s++);
    }
}

static void out_hex(uint32_t val)
{
    static const char hex[] = "0123456789ABCDEF";
    out_puts("0x");
    for (int shift = 28; shift >= 0; shift -= 4) {
        out_putc(hex[(val >> shift) & 0xFU]);
    }
}

static void say(const char *s)
{
    cur_fg = 0xFFFFFFFFU;
    out_puts(s);
}

static void say_hex(const char *label, uint32_t v)
{
    cur_fg = 0xFFFFFFFFU;
    out_puts(label);
    out_hex(v);
    out_putc('\n');
}

static void say_err(const char *s)
{
    cur_fg = 0xFFFF5050U;
    out_puts(s);
    cur_fg = 0xFFFFFFFFU;
}

/* Pause precise : get_timer() du U-Boot stock (0x4A000DE8, Thumb, en ms ; prouve par Ghidra
 * dans do_sunxi_fel : base = get_timer(0) puis get_timer(base) = temps ecoule). */
typedef uint32_t (*uboot_get_timer_t)(uint32_t base);
#define UBOOT_GET_TIMER ((uboot_get_timer_t)(uintptr_t)0x4A000DE9U)

static void busy_wait_s(uint32_t seconds)
{
    uint32_t base = UBOOT_GET_TIMER(0U);
    while (UBOOT_GET_TIMER(base) < seconds * 1000U) {
        __asm__ volatile("nop");
    }
}

static uint32_t rd32(uint32_t addr)
{
    return *(volatile uint32_t *)(uintptr_t)addr;
}

typedef void *(*uboot_blk_get_dev_t)(const char *ifname, int dev);
typedef int (*uboot_part_get_info_t)(void *bdev, const char *name, uint32_t *info);
typedef uint32_t (*uboot_blk_write_t)(void *bdev, uint32_t start, uint32_t blkcnt, const void *buf);
typedef void (*uboot_cleanup_fn_t)(void);

static uint32_t get_uboot_reloc_off(uint32_t *valid)
{
    if ((g_uboot_lr & 1U) != 0U && (g_uboot_lr & ~1U) >= 0x4A00714AU) {
        uint32_t cand = (g_uboot_lr & ~1U) - 0x4A00714AU;
        if (rd32(0x4A007120U + cand) == 0xB5702A01U) {
            *valid = 1U;
            return cand;
        }
    }
    if (rd32(0x4A007120U) == 0xB5702A01U) {
        *valid = 1U;
        return 0U;
    }
    *valid = 0U;
    return 0U;
}

static void flush_trampoline_log(void)
{
    uint32_t ok = 0U;
    uint32_t reloc_off = get_uboot_reloc_off(&ok);
    if (!ok) {
        return;
    }

    uboot_blk_get_dev_t blk_get_dev = (uboot_blk_get_dev_t)(uintptr_t)(0x4A016B35U + reloc_off);
    uboot_part_get_info_t part_get = (uboot_part_get_info_t)(uintptr_t)(0x4A00440DU + reloc_off);
    void *bdev = blk_get_dev("sunxi_flash", 0);
    if (bdev == (void *)0) {
        return;
    }

    uint32_t part_info[32];
    for (uint32_t i = 0U; i < 32U; i++) {
        part_info[i] = 0U;
    }
    if (part_get(bdev, "empty", part_info) < 0) {
        return;
    }
    if (part_info[0] != EMPTY_START_LBA || part_info[1] != EMPTY_SIZE_SECTORS) {
        return;
    }

    uintptr_t a = (uintptr_t)LOG_SCRATCH_ADDR;
    uintptr_t end = a + LOG_SCRATCH_BYTES;
    for (; a < end; a += 64U) {
        __asm__ volatile("mcr p15, 0, %0, c7, c10, 1" : : "r"(a) : "memory");
    }
    __asm__ volatile("dsb sy" : : : "memory");

    uboot_blk_write_t blk_write = *(uboot_blk_write_t *)(uintptr_t)((uintptr_t)bdev + 0x7CU);
    if (blk_write != (uboot_blk_write_t)0) {
        (void)blk_write(bdev, part_info[0] + EMPTY_LOG_REL_LBA, LOG_SCRATCH_BYTES / 512U,
                        (const void *)(uintptr_t)LOG_SCRATCH_ADDR);
    }
}

/* Code d'erreur encode aussi dans la DUREE de l'attente + ecrit dans eMMC 'empty' */
static void fail_and_hold(uint32_t code, const char *msg)
{
    fb_status_bar(1280U, 0xFFFF2222U);
    say_err(msg);
    say_hex("CODE ERREUR = ", code);
    say_err(">>> Retour a Android dans quelques secondes <<<\n");
    flush_trampoline_log();
    busy_wait_s(10U + 5U * code);
}

/* ------------------------------------------------------------------ Utils */
static uint32_t crc32_calc(const uint8_t *buf, uint32_t len)
{
    uint32_t crc = 0xFFFFFFFFU;
    for (uint32_t i = 0; i < len; i++) {
        crc ^= (uint32_t)buf[i];
        for (int b = 0; b < 8; b++) {
            uint32_t mask = (uint32_t)(-(int32_t)(crc & 1U));
            crc = (crc >> 1) ^ (0xEDB88320U & mask);
        }
    }
    return ~crc;
}

static void fast_memcpy(void *dst, const void *src, uint32_t len)
{
    uint32_t *d32 = (uint32_t *)dst;
    const uint32_t *s32 = (const uint32_t *)src;
    uint32_t words = len >> 2;
    while (words-- > 0U) {
        *d32++ = *s32++;
    }
    uint8_t *d8 = (uint8_t *)d32;
    const uint8_t *s8 = (const uint8_t *)s32;
    uint32_t rem = len & 3U;
    while (rem-- > 0U) {
        *d8++ = *s8++;
    }
}

static uint32_t read_cpsr(void)
{
    uint32_t v;
    __asm__ volatile("mrs %0, cpsr" : "=r"(v));
    return v;
}

static uint32_t read_sctlr(void)
{
    uint32_t v;
    __asm__ volatile("mrc p15, 0, %0, c1, c0, 0" : "=r"(v));
    return v;
}

static uint32_t read_midr(void)
{
    uint32_t v;
    __asm__ volatile("mrc p15, 0, %0, c0, c0, 0" : "=r"(v));
    return v;
}

/* ------------------------------------------------------------------- Main */
int trampoline_main(uint32_t self_base, uint32_t uboot_lr)
{
    g_uboot_lr = uboot_lr;
    log_len = 0U;
    volatile uint32_t *lclear = (volatile uint32_t *)(uintptr_t)LOG_SCRATCH_ADDR;
    for (uint32_t i = 0U; i < (LOG_SCRATCH_BYTES / 4U); i++) {
        lclear[i] = 0U;
    }

    /* Barre bleue = le lanceur ARM32 tourne */
    fb_status_bar(320U, 0xFF007BFFU);
    txt_clear();
    say("=== TV98 STAGE-2 v5 (log autonome eMMC) ===\n");
    say_hex("[01] base lanceur  = ", self_base);
    say_hex("[02] CPSR          = ", read_cpsr());
    say_hex("[03] SCTLR         = ", read_sctlr());
    say_hex("[04] MIDR          = ", read_midr());
    say_hex("[05] RTC GPR5      = ", RTC_GPR5);
    say_hex("[05b] uboot_lr     = ", uboot_lr);

    /* 1. Bypass one-shot vers Android stock (RTC GPR5) */
    if (RTC_GPR5 == BYPASS_MAGIC) {
        RTC_GPR5 = 0U;
        fb_status_bar(1280U, 0xFFAA00FFU);
        say("[06] Bypass Android demande (GPR5) -> retour U-Boot\n");
        flush_trampoline_log();
        busy_wait_s(10U);
        return 0;
    }

    say_hex("[05c] @+0x1000     = ", rd32(self_base + 0x1000U));
    say_hex("[05d] @+0x2000     = ", rd32(self_base + 0x2000U));

    /* 2. En-tete Stage-2 */
    const struct stage2_header *hdr =
        (const struct stage2_header *)(uintptr_t)(self_base + STAGE2_HEADER_OFF);

    say_hex("[06] magic0        = ", hdr->magic0);
    say_hex("[07] magic1        = ", hdr->magic1);
    say_hex("[08] kernel_off    = ", hdr->kernel_off);
    say_hex("[09] kernel_size   = ", hdr->kernel_size);
    say_hex("[10] dtb_off       = ", hdr->dtb_off);
    say_hex("[11] dtb_size      = ", hdr->dtb_size);
    say_hex("[12] crc attendu   = ", hdr->payload_crc32);

    if (hdr->magic0 != STAGE2_MAGIC_0 || hdr->magic1 != STAGE2_MAGIC_1) {
        fail_and_hold(1U, "ERREUR: magic TV98STG2 invalide (partition 'empty' mal lue ?)\n");
        return 0;
    }

    if (hdr->kernel_size == 0U || hdr->kernel_size > MAX_KERNEL_SIZE ||
        hdr->dtb_size == 0U || hdr->dtb_size > MAX_DTB_SIZE) {
        fail_and_hold(2U, "ERREUR: tailles kernel/dtb invalides\n");
        return 0;
    }

    uint32_t payload_end = hdr->dtb_off + hdr->dtb_size;
    if (payload_end <= hdr->kernel_off) {
        fail_and_hold(3U, "ERREUR: layout payload invalide\n");
        return 0;
    }

    uint32_t payload_len = payload_end - hdr->kernel_off;
    const uint8_t *payload_ptr = (const uint8_t *)(uintptr_t)(self_base + hdr->kernel_off);
    uint32_t calc_crc = crc32_calc(payload_ptr, payload_len);
    say_hex("[13] crc calcule   = ", calc_crc);
    if (calc_crc != hdr->payload_crc32) {
        fail_and_hold(4U, "ERREUR: CRC32 payload different (lecture partition incomplete ?)\n");
        return 0;
    }

    /* Barre jaune = CRC OK, copie en RAM */
    fb_status_bar(768U, 0xFFFFCC00U);
    say("[14] CRC OK, copie Image -> 0x40200000, DTB -> 0x44000000\n");

    fast_memcpy((void *)(uintptr_t)KERNEL_LOAD_ADDR,
                (const void *)(uintptr_t)(self_base + hdr->kernel_off),
                hdr->kernel_size);
    fast_memcpy((void *)(uintptr_t)DTB_LOAD_ADDR,
                (const void *)(uintptr_t)(self_base + hdr->dtb_off),
                hdr->dtb_size);

    /* Verification de la copie : magic "ARM\x64" a +0x38 de l'Image, FDT 0xD00DFEED (BE) */
    uint32_t arm_magic = rd32(KERNEL_LOAD_ADDR + 0x38U);
    uint32_t fdt_magic = rd32(DTB_LOAD_ADDR);
    say_hex("[15] Image+0x38    = ", arm_magic);
    say_hex("[16] DTB[0]        = ", fdt_magic);
    if (arm_magic != 0x644D5241U || fdt_magic != 0xEDFE0DD0U) {
        fail_and_hold(5U, "ERREUR: copie en RAM incoherente (magic Image/DTB absent)\n");
        return 0;
    }

    /* Barre verte = on appelle cleanup_before_linux puis BL31 */
    fb_status_bar(1280U, 0xFF00CC44U);
    say("[17] cleanup_before_linux + Appel BL31 SMC 0x8000FF04 -> AArch64...\n");
    flush_trampoline_log();
    busy_wait_s(2U);

    /* Arreter proprement sunxi_flash, DMA (0x03002000) et IRQ 74 comme boot_jump_linux stock */
    uint32_t reloc_ok = 0U;
    uint32_t reloc_off = get_uboot_reloc_off(&reloc_ok);
    if (reloc_ok) {
        uboot_cleanup_fn_t uboot_cleanup = (uboot_cleanup_fn_t)(uintptr_t)(0x4A0029E5U + reloc_off);
        uboot_cleanup();
    }

    uint32_t ret = jump_aarch64_via_bl31(KERNEL_LOAD_ADDR, DTB_LOAD_ADDR);

    /* Si on arrive ici, BL31 a REFUSE le saut et nous a rendu la main */
    fb_status_bar(1280U, 0xFFFF2222U);
    say_hex("[18] SMC revenu, r0 = ", ret);
    fail_and_hold(6U, "ERREUR: BL31 n'a pas lance le noyau (SMC retourne)\n");
    return 0;
}
