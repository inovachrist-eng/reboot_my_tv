#!/usr/bin/env bash
# ==============================================================================
# chroot-configure.sh — Configuration interne du rootfs Debian 12 ARM64 (TV98 V2)
# Execute a l'interieur du chroot pendant le build CI GitHub Actions.
# Le noyau Armbian 6.12.58-current-sunxi64 + modules swt6621s sont installes
# par le workflow CI (built-in USB/ext4/VFAT/DRM_SUN4I + AC200 + Panfrost).
# ==============================================================================
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

# Eviter les fsync excessifs et les demarrages de services pendant le chroot
mkdir -p /etc/dpkg/dpkg.cfg.d /usr/sbin /etc/default
echo "force-unsafe-io" > /etc/dpkg/dpkg.cfg.d/01-unsafe-io
cat > /usr/sbin/policy-rc.d <<'EOF'
#!/bin/sh
exit 101
EOF
chmod +x /usr/sbin/policy-rc.d

# 1. Pre-configurer clavier AZERTY francais (fr/latin9) avant installation
cat > /etc/default/keyboard <<'EOF'
XKBMODEL="pc105"
XKBLAYOUT="fr"
XKBVARIANT="latin9"
XKBOPTIONS=""
BACKSPACE="guess"
EOF

apt-get update -qq

# 2. Base systeme + stabilite desktop (libpam-systemd, dbus-x11, gvfs, polkit) + mDNS
apt-get install -y -qq --no-install-recommends \
    systemd systemd-sysv systemd-timesyncd libpam-systemd udev dbus dbus-x11 \
    sudo locales tzdata ca-certificates kmod \
    kbd console-setup keyboard-configuration \
    openssh-server network-manager wpasupplicant wireless-regdb avahi-daemon libnss-mdns \
    iputils-ping curl git htop nano cloud-guest-utils e2fsprogs dosfstools \
    zram-tools ufw python3

# 3. Pile graphique X11 + Mesa/Panfrost + SVG (librsvg2-common) + polices + bureau XFCE TV complet + apps essentielles
apt-get install -y -qq --no-install-recommends \
    xserver-xorg-core xserver-xorg-video-fbdev xserver-xorg-input-libinput xfonts-base x11-xserver-utils \
    libgl1-mesa-dri mesa-utils librsvg2-common shared-mime-info \
    gvfs gvfs-backends lxpolkit xdg-utils xdg-user-dirs at-spi2-core tumbler \
    lightdm lightdm-gtk-greeter xfce4-session xfwm4 xfdesktop4 xfce4-panel \
    xfce4-terminal xfce4-settings thunar thunar-archive-plugin file-roller \
    mousepad ristretto xinit \
    xfce4-whiskermenu-plugin xfce4-notifyd xfce4-power-manager xfce4-pulseaudio-plugin \
    network-manager-gnome arc-theme papirus-icon-theme \
    fonts-noto-core fonts-noto-color-emoji fonts-jetbrains-mono fonts-dejavu-core \
    firefox-esr mpv celluloid pipewire-audio pavucontrol

# Mettre a jour le cache gdk-pixbuf (SVG) et fontconfig
if command -v update-gdk-pixbuf-loaders >/dev/null 2>&1; then
    update-gdk-pixbuf-loaders || true
fi
fc-cache -f || true

# 4. Identite reseau, mDNS, locales et utilisateur inova (aucun secret, pas de NOPASSWD: ALL)
echo "tv98" > /etc/hostname
cat > /etc/hosts <<'EOF'
127.0.0.1 localhost
127.0.1.1 tv98
EOF

sed -i 's/^# *fr_FR.UTF-8/fr_FR.UTF-8/' /etc/locale.gen
sed -i 's/^# *en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen
locale-gen
echo "LANG=fr_FR.UTF-8" > /etc/default/locale

useradd -m -s /bin/bash -G sudo,video,audio,netdev,plugdev,adm,systemd-journal inova
passwd -l root
passwd -l inova

# 5. Autologin LightDM sur le bureau XFCE TV (desactivable d'un geste via `tv cli`)
mkdir -p /etc/lightdm/lightdm.conf.d
cat > /etc/lightdm/lightdm.conf.d/50-tv98-autologin.conf <<'EOF'
[Seat:*]
autologin-user=inova
autologin-user-timeout=0
user-session=xfce
EOF

# 6. ZRAM 50% en LZ4 pour fluidite sur 2 Gio RAM
cat > /etc/default/zramswap <<'EOF'
ALGO=lz4
PERCENT=50
PRIORITY=100
EOF

# 7. Demarrage direct sur XFCE TV (bascule 24h/24 via `tv cli`)
systemctl set-default graphical.target
systemctl enable ssh NetworkManager systemd-timesyncd avahi-daemon zramswap

# 8. Supprimer les cles d'hote SSH et vider machine-id (regeneres au 1er boot par tv98-firstboot.sh)
rm -f /etc/ssh/ssh_host_*
truncate -s 0 /etc/machine-id
rm -f /var/lib/dbus/machine-id

# 9. Nettoyage chroot
rm -f /usr/sbin/policy-rc.d /etc/dpkg/dpkg.cfg.d/01-unsafe-io
apt-get clean
rm -rf /var/lib/apt/lists/*
