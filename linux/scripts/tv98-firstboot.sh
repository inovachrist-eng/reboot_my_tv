#!/usr/bin/env bash
# ==============================================================================
# tv98-firstboot.sh — Initialisation au premier demarrage de la cle USB Linux V2
# - Regenere machine-id et les cles d'hote SSH uniques (H13)
# - Installe d'eventuels firmwares locaux (/boot/tv98_firmware/* -> /lib/firmware/)
# - S'assure que le compte principal `inova` existe et est configure
# - Importe la cle SSH publique (/boot/ssh_authorized_keys) et le hash de mot de passe
#   local (/boot/tv98_passwd_hash) puis les supprime de la partition FAT32 (H10)
# - Importe la config Wi-Fi (/boot/tv98_wifi.nmconnection), charge le pilote Wi-Fi et la supprime
# - Configure UFW (SSH 22/tcp + mDNS 5353/udp) et etend la partition racine ext4
# - Execute le diagnostic automatique (/boot/tv98-boot-diag.log)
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

# 1b. Garantir la presence du compte principal `inova`
if ! id -u "$TARGET_USER" >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,video,audio,netdev,plugdev,adm,systemd-journal "$TARGET_USER"
    passwd -l "$TARGET_USER"
    logger -t tv98-firstboot "Utilisateur $TARGET_USER cree."
fi

install -d -m 755 -o "$TARGET_USER" -g "$TARGET_USER" "/home/$TARGET_USER/Desktop"
chown -R "${TARGET_USER}:${TARGET_USER}" "/home/$TARGET_USER/Desktop"

# 1c. Importer d'eventuels firmwares Wi-Fi/BT locaux deposes sur /boot/tv98_firmware/
if [[ -d /boot/tv98_firmware ]]; then
    install -d -m 755 /lib/firmware/seekwave
    for fw in /boot/tv98_firmware/*; do
        [[ -f "$fw" ]] || continue
        install -m 644 -o root -g root "$fw" "/lib/firmware/seekwave/$(basename "$fw")"
        install -m 644 -o root -g root "$fw" "/lib/firmware/$(basename "$fw")"
    done
    rm -rf /boot/tv98_firmware
    modprobe -r swt6621s_wifi skw_sdio_lite 2>/dev/null || true
    logger -t tv98-firstboot "Firmwares locaux installes dans /lib/firmware/seekwave et /lib/firmware."
fi

# 2. Importer la cle SSH publique si deposee sur la partition boot FAT32 (H10)
if [[ -f /boot/ssh_authorized_keys ]]; then
    install -d -m 700 -o "$TARGET_USER" -g "$TARGET_USER" "/home/$TARGET_USER/.ssh"
    cat /boot/ssh_authorized_keys >> "/home/$TARGET_USER/.ssh/authorized_keys"
    rm -f /boot/ssh_authorized_keys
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

# 4. Importer la connexion Wi-Fi NetworkManager deposee localement (zero secret en Git)
if [[ -f /boot/tv98_wifi.nmconnection ]]; then
    install -d -m 700 /etc/NetworkManager/system-connections
    install -m 600 -o root -g root /boot/tv98_wifi.nmconnection /etc/NetworkManager/system-connections/tv98-wifi.nmconnection
    rm -f /boot/tv98_wifi.nmconnection
    modprobe skw_sdio_lite || true
    modprobe swt6621s_wifi || true
    systemctl try-reload-or-restart NetworkManager || true
    sleep 2
    nmcli con reload || true
    nmcli con up tv98-wifi || true
    logger -t tv98-firstboot "Configuration Wi-Fi importee et activee."
fi

# 4b. Regles pare-feu UFW : autoriser SSH (22/tcp) et mDNS (5353/udp)
if command -v ufw >/dev/null 2>&1; then
    ufw allow 22/tcp >/dev/null 2>&1 || true
    ufw allow 5353/udp >/dev/null 2>&1 || true
fi

# 5. Etendre la partition racine (ex: /dev/sda2) sur tout le disque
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

# 6. Diagnostic automatique sur /boot
if [[ -x /usr/local/sbin/tv98-boot-diag.sh ]]; then
    /usr/local/sbin/tv98-boot-diag.sh || true
fi

mkdir -p "$(dirname "$STAMP")"
date -u > "$STAMP"
systemctl disable tv98-firstboot.service || true
