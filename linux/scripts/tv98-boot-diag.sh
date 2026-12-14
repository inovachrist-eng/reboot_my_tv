#!/usr/bin/env bash
# ==============================================================================
# tv98-boot-diag.sh — Ecrit un diagnostic compact sur /boot/tv98-boot-diag.log
# Sans aucun secret. Execute automatiquement au boot (tv98-boot-diag.service).
# ==============================================================================
set -u

OUT="/boot/tv98-boot-diag.log"
[[ -d /boot ]] || exit 0

{
    echo "=== TV98 BOOT DIAG ==="
    date -u || true
    uname -a || true
    echo "--- ip -br a ---"
    ip -br a 2>&1 || true
    echo "--- nmcli dev status ---"
    nmcli dev status 2>&1 || true
    echo "--- /dev/dri & /sys/bus/sdio/devices ---"
    ls -la /dev/dri /sys/bus/sdio/devices 2>&1 || true
    head -n 1 /sys/bus/sdio/devices/*/vendor /sys/bus/sdio/devices/*/device 2>/dev/null || true
    echo "--- lsmod (net/drm/wifi) ---"
    lsmod 2>/dev/null | grep -iE 'ac200|dwmac|stmmac|panfrost|sun4i|skw|swt6621|cfg80211' || true
    echo "--- free -m ---"
    free -m 2>&1 || true
    echo "--- systemctl --failed ---"
    systemctl --failed --no-pager 2>&1 || true
    echo "--- dmesg (filtre hw) ---"
    dmesg 2>/dev/null | grep -iE 'ac200|gmac|emac|sun4i|hdmi|panfrost|mmc1|sdio|skw|swt6621|axp|error' | tail -n 60 || true
} > "$OUT" 2>&1 || true
sync || true
