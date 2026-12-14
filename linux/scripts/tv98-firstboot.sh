#!/usr/bin/env bash
# ==============================================================================
# tv98-firstboot.sh — Initialisation au premier demarrage de la cle USB Linux
# - Regenere machine-id et les cles d'hote SSH uniques (H13)
# - S'assure que le compte principal `inova` existe et est configure (sudoers, LightDM, worker)
# - Importe la cle SSH publique (/boot/ssh_authorized_keys) et le hash de mot de passe
#   local (/boot/tv98_passwd_hash) puis les supprime de la partition FAT32 (H10)
# - Importe une eventuelle config Wi-Fi (/boot/tv98_wifi.nmconnection)
# - Etend la partition racine ext4 sur toute la capacite de la cle USB
# - Ecrit un diagnostic synthese dans /boot/tv98-linux-diag.log
# ==============================================================================
set -euo pipefail

STAMP="/var/lib/tv98-firstboot.done"
TARGET_USER="inova"

if [[ -f "$STAMP" ]]; then
    exit 0
fi

# 1. Identite unique : machine-id + cles d'hote SSH (H13)
if [[ ! -s /etc/machine-id ]]; then
    systemd-machine-id-setup
fi

if ! ls /etc/ssh/ssh_host_*_key >/dev/null 2>&1; then
    ssh-keygen -A
    systemctl try-restart ssh || true
    logger -t tv98-firstboot "Cles d'hote SSH uniques generees."
fi

# 1b. Garantir la presence du compte principal `inova` (migration propre depuis tvbox si existant)
if ! id -u "$TARGET_USER" >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,video,audio,netdev,plugdev "$TARGET_USER"
    passwd -l "$TARGET_USER"
    logger -t tv98-firstboot "Utilisateur $TARGET_USER cree."
fi

install -d -m 755 -o "$TARGET_USER" -g "$TARGET_USER" "/home/$TARGET_USER/Desktop"
if [[ ! -f "/home/$TARGET_USER/Desktop/toggle-gui.desktop" && -f /home/tvbox/Desktop/toggle-gui.desktop ]]; then
    cp /home/tvbox/Desktop/toggle-gui.desktop "/home/$TARGET_USER/Desktop/toggle-gui.desktop"
    chmod 755 "/home/$TARGET_USER/Desktop/toggle-gui.desktop"
fi
chown -R "${TARGET_USER}:${TARGET_USER}" "/home/$TARGET_USER/Desktop"

# Mettre a jour sudoers (toggle-gui uniquement, sans NOPASSWD: ALL), LightDM et worker
cat > /etc/sudoers.d/tv98-toggle-gui <<EOF
${TARGET_USER} ALL=(root) NOPASSWD: /usr/local/sbin/toggle-gui.sh
EOF
chmod 440 /etc/sudoers.d/tv98-toggle-gui
visudo -cf /etc/sudoers.d/tv98-toggle-gui

if [[ -f /etc/lightdm/lightdm.conf.d/50-tv98-autologin.conf ]]; then
    sed -i "s/^autologin-user=.*/autologin-user=${TARGET_USER}/" /etc/lightdm/lightdm.conf.d/50-tv98-autologin.conf
fi

if [[ -f /etc/systemd/system/tv98-worker@.service ]]; then
    sed -i "s/^User=.*/User=${TARGET_USER}/" /etc/systemd/system/tv98-worker@.service
fi

# 2. Importer la cle SSH publique si deposee sur la partition boot FAT32 (H10)
if [[ -f /boot/ssh_authorized_keys || -f /home/tvbox/.ssh/authorized_keys ]]; then
    install -d -m 700 -o "$TARGET_USER" -g "$TARGET_USER" "/home/$TARGET_USER/.ssh"
    if [[ -f /home/tvbox/.ssh/authorized_keys ]]; then
        cat /home/tvbox/.ssh/authorized_keys >> "/home/$TARGET_USER/.ssh/authorized_keys"
    fi
    if [[ -f /boot/ssh_authorized_keys ]]; then
        cat /boot/ssh_authorized_keys >> "/home/$TARGET_USER/.ssh/authorized_keys"
        rm -f /boot/ssh_authorized_keys
    fi
    sort -u -o "/home/$TARGET_USER/.ssh/authorized_keys" "/home/$TARGET_USER/.ssh/authorized_keys"
    chown "${TARGET_USER}:${TARGET_USER}" "/home/$TARGET_USER/.ssh/authorized_keys"
    chmod 600 "/home/$TARGET_USER/.ssh/authorized_keys"
    logger -t tv98-firstboot "Cle SSH publique importee pour $TARGET_USER."
fi

# 3. Importer le hash SHA-512 local du mot de passe (console locale + sudo, zero secret en Git)
if [[ -f /boot/tv98_passwd_hash ]]; then
    HASH_LINE="$(head -n1 /boot/tv98_passwd_hash | tr -d '\r')"
    case "$HASH_LINE" in
        "${TARGET_USER}:\$6\$"*)
            printf '%s\n' "$HASH_LINE" | chpasswd -e
            logger -t tv98-firstboot "Mot de passe local (hash SHA-512) applique pour $TARGET_USER."
            ;;
        *)
            logger -t tv98-firstboot "Format invalide dans /boot/tv98_passwd_hash (attendu ${TARGET_USER}:\$6\$...)."
            ;;
    esac
    rm -f /boot/tv98_passwd_hash
fi

# 4. Importer une connexion Wi-Fi NetworkManager optionnelle deposee localement
if [[ -f /boot/tv98_wifi.nmconnection ]]; then
    install -d -m 700 /etc/NetworkManager/system-connections
    install -m 600 -o root -g root /boot/tv98_wifi.nmconnection /etc/NetworkManager/system-connections/tv98-wifi.nmconnection
    rm -f /boot/tv98_wifi.nmconnection
    systemctl try-reload-or-restart NetworkManager || true
    logger -t tv98-firstboot "Configuration Wi-Fi importee."
fi

# 5. Etendre la partition racine (ex: /dev/sda2 ou /dev/mmcblk0p2) sur tout le disque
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

# 5b. Nettoyage auto d'un eventuel initrd-overlay.img de mise a jour one-shot
if [[ -f /boot/initrd-overlay.img && -f /boot/extlinux/extlinux.conf ]]; then
    sed -i -e 's|INITRD /initrd-overlay\.img|INITRD /initrd.img|' \
           -e 's|root=LABEL=TV98ROOT rw |root=LABEL=TV98ROOT ro |' \
           /boot/extlinux/extlinux.conf
    rm -f /boot/initrd-overlay.img
    logger -t tv98-firstboot "initrd-overlay.img nettoye et extlinux.conf restaure."
fi

# 6. Rapport de diagnostic sur /boot (lisible sans SSH si besoin)
{
    echo "=== TV98 LINUX FIRSTBOOT DIAG ==="
    date -u || true
    uname -a || true
    echo "--- id $TARGET_USER ---"
    id "$TARGET_USER" || true
    echo "--- shadow prefix ---"
    awk -F: -v u="$TARGET_USER" '$1==u {print $1 ":" substr($2,1,4)}' /etc/shadow || true
    echo "--- tv98-apply.log ---"
    cat /var/log/tv98-apply.log 2>/dev/null || echo "(absent)"
    echo "--- lsblk ---"
    lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT || true
    echo "--- df -h ---"
    df -h / /boot || true
    echo "--- systemctl --failed ---"
    systemctl --failed --no-pager || true
} > /boot/tv98-linux-diag.log 2>&1 || true

mkdir -p "$(dirname "$STAMP")"
date -u > "$STAMP"
systemctl disable tv98-firstboot.service || true
