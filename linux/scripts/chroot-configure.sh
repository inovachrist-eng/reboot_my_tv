#!/usr/bin/env bash
# ==============================================================================
# chroot-configure.sh — Configuration interne du rootfs Debian 12 ARM64 (TV98 V1)
# Execute a l'interieur du chroot pendant le build CI GitHub Actions.
# ==============================================================================
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

# Eviter les fsync excessifs et les demarrages de services pendant le chroot
mkdir -p /etc/dpkg/dpkg.cfg.d /usr/sbin
echo "force-unsafe-io" > /etc/dpkg/dpkg.cfg.d/01-unsafe-io
cat > /usr/sbin/policy-rc.d <<'EOF'
#!/bin/sh
exit 101
EOF
chmod +x /usr/sbin/policy-rc.d

apt-get update -qq

# 1. Pre-configurer initramfs-tools en gzip (rapide sous QEMU) + modules USB/MMC/H616
apt-get install -y -qq --no-install-recommends initramfs-tools gzip
mkdir -p /etc/initramfs-tools/conf.d
cat > /etc/initramfs-tools/conf.d/99-tv98-fast.conf <<'EOF'
COMPRESS=gzip
EOF

cat >> /etc/initramfs-tools/modules <<'EOF'
ehci_hcd
ehci_platform
ohci_hcd
ohci_platform
phy_sun4i_usb
usb_storage
uas
sd_mod
sunxi_mmc
axp20x_i2c
axp20x-regulator
simpledrm
EOF

# 2. Installer le noyau Debian 6.12 backports et le figer pour V1 (H9)
INITRD=No apt-get install -y -qq --no-install-recommends -t bookworm-backports \
    linux-image-arm64
apt-mark hold linux-image-arm64

# 3. Pre-configurer clavier AZERTY (fr/latin9) + Base systeme + NTP/Wi-Fi (H12) + mode 24h/24 + XFCE/LightDM
mkdir -p /etc/default
cat > /etc/default/keyboard <<'EOF'
XKBMODEL="pc105"
XKBLAYOUT="fr"
XKBVARIANT="latin9"
XKBOPTIONS=""
BACKSPACE="guess"
EOF

apt-get install -y -qq --no-install-recommends \
    systemd systemd-sysv systemd-timesyncd udev dbus sudo locales tzdata ca-certificates \
    kbd console-setup keyboard-configuration \
    openssh-server network-manager wpasupplicant wireless-regdb avahi-daemon \
    iputils-ping curl git htop nano cloud-guest-utils e2fsprogs dosfstools \
    zram-tools ufw python3 \
    xserver-xorg-core xserver-xorg-video-fbdev xserver-xorg-input-libinput \
    lightdm lightdm-gtk-greeter xfce4-session xfwm4 xfdesktop4 xfce4-panel \
    xfce4-terminal xfce4-settings thunar mousepad xinit fonts-dejavu-core \
    adwaita-icon-theme policykit-1

# 4. Une SEULE generation d'initramfs (gzip) avec les modules USB/SD/H616
KVER="$(find /lib/modules -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n1)"
echo "Generation unique initramfs pour noyau : $KVER"
update-initramfs -c -k "$KVER"
apt-mark hold "linux-image-${KVER}" || true

# 5. Identite reseau, locales et utilisateur inova (H10, H11 : aucun secret, pas de NOPASSWD: ALL)
echo "tv98" > /etc/hostname
cat > /etc/hosts <<'EOF'
127.0.0.1 localhost
127.0.1.1 tv98
EOF

sed -i 's/^# *fr_FR.UTF-8/fr_FR.UTF-8/' /etc/locale.gen
sed -i 's/^# *en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen
locale-gen
echo "LANG=fr_FR.UTF-8" > /etc/default/locale

useradd -m -s /bin/bash -G sudo,video,audio,netdev,plugdev inova
passwd -l root
passwd -l inova

# H11 : sudo protege par mot de passe (groupe sudo) ; exception NOPASSWD strictement limitee a toggle-gui.sh
cat > /etc/sudoers.d/tv98-toggle-gui <<'EOF'
inova ALL=(root) NOPASSWD: /usr/local/sbin/toggle-gui.sh
EOF
chmod 440 /etc/sudoers.d/tv98-toggle-gui
visudo -cf /etc/sudoers.d/tv98-toggle-gui

# 6. Autologin LightDM (actif uniquement quand l'utilisateur bascule en mode GUI via toggle-gui.sh)
mkdir -p /etc/lightdm/lightdm.conf.d
cat > /etc/lightdm/lightdm.conf.d/50-tv98-autologin.conf <<'EOF'
[Seat:*]
autologin-user=inova
autologin-user-timeout=0
user-session=xfce
EOF

# ZRAM 50% en LZ4 pour fluidite sur 2 Gio RAM
cat > /etc/default/zramswap <<'EOF'
ALGO=lz4
PERCENT=50
PRIORITY=100
EOF

# H14 : V1 demarre en console (multi-user.target) ; XFCE/LightDM activable via toggle-gui.sh gui
systemctl set-default multi-user.target
systemctl enable ssh NetworkManager systemd-timesyncd avahi-daemon zramswap

# H13 : Supprimer les cles d'hote SSH et vider machine-id (regeneres au 1er boot par tv98-firstboot.sh)
rm -f /etc/ssh/ssh_host_*
truncate -s 0 /etc/machine-id
rm -f /var/lib/dbus/machine-id

# Nettoyage chroot
rm -f /usr/sbin/policy-rc.d /etc/dpkg/dpkg.cfg.d/01-unsafe-io
apt-get clean
rm -rf /var/lib/apt/lists/*
