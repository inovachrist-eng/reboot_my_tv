#!/usr/bin/env bash
# ==============================================================================
# network-autoreconnect.sh — Surveillance et reconnexion reseau automatique 24/24
# ==============================================================================
set -euo pipefail

PING_TARGETS=("1.1.1.1" "9.9.9.9")
GW_IP="$(ip route show default 2>/dev/null | awk '/default/ {print $3; exit}' || true)"

is_online() {
    if [[ -n "$GW_IP" ]] && ping -c 1 -W 2 "$GW_IP" >/dev/null 2>&1; then
        return 0
    fi
    local target
    for target in "${PING_TARGETS[@]}"; do
        if ping -c 1 -W 3 "$target" >/dev/null 2>&1; then
            return 0
        fi
    done
    return 1
}

if is_online; then
    exit 0
fi

logger -t network-autoreconnect "Perte reseau detectee, tentative de reconnexion..."

if command -v nmcli >/dev/null 2>&1; then
    nmcli networking off || true
    sleep 2
    nmcli networking on || true
    nmcli device connect eth0 >/dev/null 2>&1 || true
    nmcli device connect wlan0 >/dev/null 2>&1 || true
elif systemctl is-active --quiet systemd-networkd; then
    systemctl restart systemd-networkd
fi

sleep 5
if is_online; then
    logger -t network-autoreconnect "Reconnexion reseau reussie."
    exit 0
fi

logger -t network-autoreconnect "Echec reconnexion reseau apres relance."
exit 1
