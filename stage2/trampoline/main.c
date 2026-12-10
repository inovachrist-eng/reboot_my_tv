/*
 * TV98 (Allwinner H616) — Stage-2 ARM32 Trampoline Logic
 *
 * - Affiche le diagnostic sur UART0 (0x05000000, deja initialise par U-Boot)
 * - Verifie le flag bypass one-shot dans RTC GPR5 (0x07090114) :
 *     Si GPR5 == 0x54563938 ("TV98"), efface GPR5 et retourne 0 -> Android stock !
 * - Verifie l'en-tete TV98STG2 + CRC32 de l'image Stage-2
 * - Copie le noyau AArch64 (Image) -> 0x40080000 et le DTB -> 0x44000000
 * - Bascule en AArch64 via BL31 SMC 0x8000FF04
 */

#include <stdint.h>

#define UART0_BASE          0x05000000U
#define UART0_THR           (*(volatile uint32_t *)(UART0_BASE + 0x00U))
#define UART0_LSR           (*(volatile uint32_t *)(UART0_BASE + 0x14U))
#define UART_LSR_THRE       (1U << 5)

/* Allwinner H616 RTC General Purpose Registers (0x07090000 + 0x100 + n*4) */
/* GPR0..3 peuvent etre utilises par le BSP ; GPR5 (+0x114) est libre pour notre bypass */
#define RTC_GPR5            (*(volatile uint32_t *)(0x07090114U))
#define BYPASS_MAGIC        0x54563938U  /* "TV98" */

/* Adresses RAM cibles (sous BL31 @ 0x48000000).
 * Linux 6.12 AArch64 a text_offset=0 : alignement strict 2 Mio obligatoire (0x40200000). */
#define KERNEL_LOAD_ADDR    0x40200000U
#define DTB_LOAD_ADDR       0x44000000U

/* Framebuffer HDMI U-Boot (disp_reserve=3686400,0xbbf26ac0, 1280x720 ARGB8888)
 * pour barre de progression visuelle sans cable UART. */
#define FB_BASE_ADDR        0xBBF26AC0U
#define FB_WIDTH            1280U
#define FB_BAR_HEIGHT       16U

#define STAGE2_HEADER_OFF   0x1000U
#define STAGE2_MAGIC_0      0x38395654U  /* "TV98" LE */
#define STAGE2_MAGIC_1      0x32475453U  /* "STG2" LE */
#define MAX_KERNEL_SIZE     (15U * 1024U * 1024U)
#define MAX_DTB_SIZE        (512U * 1024U)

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

extern void jump_aarch64_via_bl31(uint32_t kernel_addr, uint32_t dtb_addr);

static void uart_putc(char c)
{
    uint32_t timeout = 100000U;
    while (((UART0_LSR & UART_LSR_THRE) == 0U) && (timeout > 0U)) {
        timeout--;
    }
    UART0_THR = (uint32_t)(unsigned char)c;
}

static void uart_puts(const char *s)
{
    while (*s != '\0') {
        if (*s == '\n') {
            uart_putc('\r');
        }
        uart_putc(*s++);
    }
}

static void uart_puthex(uint32_t val)
{
    static const char hex[] = "0123456789ABCDEF";
    uart_puts("0x");
    for (int shift = 28; shift >= 0; shift -= 4) {
        uart_putc(hex[(val >> shift) & 0xFU]);
    }
}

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

static void fb_status_bar(uint32_t width_px, uint32_t argb)
{
    volatile uint32_t *fb = (volatile uint32_t *)(uintptr_t)FB_BASE_ADDR;
    if (width_px > FB_WIDTH) {
        width_px = FB_WIDTH;
    }
    for (uint32_t y = 0U; y < FB_BAR_HEIGHT; y++) {
        volatile uint32_t *row = fb + (y * FB_WIDTH);
        for (uint32_t x = 0U; x < width_px; x++) {
            row[x] = argb;
        }
    }
}

int trampoline_main(uint32_t self_base)
{
    /* Barre bleue (25%) = trampoline ARM32 demarre */
    fb_status_bar(320U, 0xFF007BFFU);
    uart_puts("\n[TV98-STAGE2] Demarrage trampoline ARM32 @ ");
    uart_puthex(self_base);
    uart_puts("\n");

    /* 1. Verifier bypass one-shot vers Android stock (RTC GPR5) */
    if (RTC_GPR5 == BYPASS_MAGIC) {
        RTC_GPR5 = 0U;
        fb_status_bar(1280U, 0xFFAA00FFU);
        uart_puts("[TV98-STAGE2] Bypass Android detecte (GPR5) -> retour U-Boot stock\n");
        return 0;
    }

    /* 2. Lire et valider l'en-tete Stage-2 a +0x1000 */
    const struct stage2_header *hdr =
        (const struct stage2_header *)(uintptr_t)(self_base + STAGE2_HEADER_OFF);

    if (hdr->magic0 != STAGE2_MAGIC_0 || hdr->magic1 != STAGE2_MAGIC_1) {
        fb_status_bar(1280U, 0xFFFF2222U);
        uart_puts("[TV98-STAGE2] ERREUR magic invalide -> retour Android stock\n");
        return 0;
    }

    if (hdr->kernel_size == 0U || hdr->kernel_size > MAX_KERNEL_SIZE ||
        hdr->dtb_size == 0U || hdr->dtb_size > MAX_DTB_SIZE) {
        fb_status_bar(1280U, 0xFFFF2222U);
        uart_puts("[TV98-STAGE2] ERREUR tailles kernel/dtb invalides -> retour Android\n");
        return 0;
    }

    /* Verification CRC32 (kernel + dtb contigus a partir de kernel_off) */
    uint32_t payload_end = hdr->dtb_off + hdr->dtb_size;
    if (payload_end <= hdr->kernel_off) {
        fb_status_bar(1280U, 0xFFFF2222U);
        uart_puts("[TV98-STAGE2] ERREUR layout payload -> retour Android\n");
        return 0;
    }
    uint32_t payload_len = payload_end - hdr->kernel_off;
    const uint8_t *payload_ptr = (const uint8_t *)(uintptr_t)(self_base + hdr->kernel_off);
    uint32_t calc_crc = crc32_calc(payload_ptr, payload_len);
    if (calc_crc != hdr->payload_crc32) {
        fb_status_bar(1280U, 0xFFFF2222U);
        uart_puts("[TV98-STAGE2] ERREUR CRC32 payload (calc=");
        uart_puthex(calc_crc);
        uart_puts(" attendu=");
        uart_puthex(hdr->payload_crc32);
        uart_puts(") -> retour Android stock\n");
        return 0;
    }

    /* Barre jaune (60%) = CRC32 valide, copie Image -> 0x40200000 et DTB -> 0x44000000 */
    fb_status_bar(768U, 0xFFFFCC00U);
    uart_puts("[TV98-STAGE2] CRC32 OK. Copie Image (");
    uart_puthex(hdr->kernel_size);
    uart_puts(") -> 0x40200000, DTB -> 0x44000000\n");

    fast_memcpy((void *)(uintptr_t)KERNEL_LOAD_ADDR,
                (const void *)(uintptr_t)(self_base + hdr->kernel_off),
                hdr->kernel_size);

    fast_memcpy((void *)(uintptr_t)DTB_LOAD_ADDR,
                (const void *)(uintptr_t)(self_base + hdr->dtb_off),
                hdr->dtb_size);

    /* Barre verte (100%) = copie terminee, appel BL31 SMC 0x8000FF04 -> AArch64 */
    fb_status_bar(1280U, 0xFF00CC44U);
    uart_puts("[TV98-STAGE2] Bascule AArch64 via BL31 SMC 0x8000FF04...\n");
    jump_aarch64_via_bl31(KERNEL_LOAD_ADDR, DTB_LOAD_ADDR);

    return 0;
}
