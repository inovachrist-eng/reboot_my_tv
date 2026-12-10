#!/usr/bin/env bash
# ==============================================================================
# tv98-firstboot.sh — Initialisation au premier demarrage de la cle USB Linux
# - Etend la partition racine ext4 sur toute la capacite de la cle USB
# - Importe la cle SSH publique depuis /boot/ssh_authorized_keys (sans secret en Git)
# ==============================================================================
set -euo pipefail

STAMP="/var/lib/tv98-firstboot.done"
if [[ -f "$STAMP" ]]; then
    exit 0
fi

# 1. Importer la cle SSH publique si deposee sur la partition boot FAT32
if [[ -f /boot/ssh_authorized_keys ]]; then
    install -d -m 700 -o tvbox -g tvbox /home/tvbox/.ssh
    cat /boot/ssh_authorized_keys >> /home/tvbox/.ssh/authorized_keys
    sort -u -o /home/tvbox/.ssh/authorized_keys /home/tvbox/.ssh/authorized_keys
    chown tvbox:tvbox /home/tvbox/.ssh/authorized_keys
    chmod 600 /home/tvbox/.ssh/authorized_keys
    rm -f /boot/ssh_authorized_keys
    logger -t tv98-firstboot "Cle SSH publique importee pour tvbox."
fi

# 2. Etendre la partition racine (ex: /dev/sda2 ou /dev/mmcblk0p2) sur tout le disque
ROOT_DEV="$(findmnt -n -o SOURCE / || true)"
if [[ -n "$ROOT_DEV" ]] && command -v growpart >/dev/null 2>&1; then
    DISK="$(lsblk -no PKNAME "$ROOT_DEV" 2>/dev/null | head -n1 || true)"
    PARTNUM="$(cat "/sys/class/block/$(basename "$ROOT_DEV")/partition" 2>/dev/null || true)"
    if [[ -n "$DISK" && -n "$PARTNUM" ]]; then
        growpart "/dev/$DISK" "$PARTNUM" || true
        resize2fs "$ROOT_DEV" || true
        logger -t tv98-firstboot "Partition racine $ROOT_DEV etendue."
    fi
fi

mkdir -p "$(dirname "$STAMP")"
date -u > "$STAMP"
systemctl disable tv98-firstboot.service || true
