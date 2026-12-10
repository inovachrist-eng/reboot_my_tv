#!/usr/bin/env bash
# ==============================================================================
# chroot-configure.sh — Configuration interne du rootfs Debian 12 ARM64 (TV98)
# Execute a l'interieur du chroot pendant le build CI GitHub Actions.
# ==============================================================================
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

# Eviter les appels fsync excessifs et les redemarrages de services dans le chroot
mkdir -p /etc/dpkg/dpkg.cfg.d /usr/sbin
echo "force-unsafe-io" > /etc/dpkg/dpkg.cfg.d/01-unsafe-io
cat > /usr/sbin/policy-rc.d <<'EOF'
#!/bin/sh
exit 101
EOF
chmod +x /usr/sbin/policy-rc.d

apt-get update -qq

# 1. Pre-configurer initramfs-tools en gzip (30x plus rapide que zstd sous QEMU)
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
axp20x_regulator
simpledrm
EOF

# 2. Installer le noyau Debian 6.12 backports (sans regenerer 2 fois l'initrd pendant apt)
INITRD=No apt-get install -y -qq --no-install-recommends -t bookworm-backports \
    linux-image-arm64

# 3. Base systeme + mode 24h/24 + interface TV legere XFCE
apt-get install -y -qq --no-install-recommends \
    systemd systemd-sysv udev dbus sudo locales tzdata ca-certificates \
    openssh-server network-manager avahi-daemon iputils-ping curl git htop nano \
    cloud-guest-utils e2fsprogs dosfstools zram-tools ufw python3 \
    xserver-xorg-core xserver-xorg-video-fbdev xserver-xorg-input-libinput \
    lightdm lightdm-gtk-greeter xfce4-session xfwm4 xfdesktop4 xfce4-panel \
    xfce4-terminal xfce4-settings thunar mousepad xinit fonts-dejavu-core \
    adwaita-icon-theme policykit-1

# 4. Une SEULE generation d'initramfs (en gzip rapide) avec tous les modules USB/SD/H616
KVER="$(find /lib/modules -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n1)"
echo "Generation unique initramfs pour noyau : $KVER"
update-initramfs -c -k "$KVER"

# 5. Identite reseau, locales et utilisateur tvbox (aucun mot de passe en dur)
echo "tv98" > /etc/hostname
cat > /etc/hosts <<'EOF'
127.0.0.1 localhost
127.0.1.1 tv98
EOF

sed -i 's/^# *fr_FR.UTF-8/fr_FR.UTF-8/' /etc/locale.gen
sed -i 's/^# *en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen
locale-gen
echo "LANG=fr_FR.UTF-8" > /etc/default/locale

useradd -m -s /bin/bash -G sudo,video,audio,netdev,plugdev tvbox
passwd -l root
passwd -l tvbox
echo "tvbox ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/tv98-tvbox
chmod 440 /etc/sudoers.d/tv98-tvbox

# 6. Autologin LightDM pour usage TV immediat + ZRAM 50% LZ4 (2 Gio RAM)
mkdir -p /etc/lightdm/lightdm.conf.d
cat > /etc/lightdm/lightdm.conf.d/50-tv98-autologin.conf <<'EOF'
[Seat:*]
autologin-user=tvbox
autologin-user-timeout=0
user-session=xfce
EOF

cat > /etc/default/zramswap <<'EOF'
ALGO=lz4
PERCENT=50
PRIORITY=100
EOF

systemctl set-default graphical.target
systemctl enable ssh NetworkManager avahi-daemon zramswap

# Nettoyage chroot
rm -f /usr/sbin/policy-rc.d /etc/dpkg/dpkg.cfg.d/01-unsafe-io
apt-get clean
rm -rf /var/lib/apt/lists/*
