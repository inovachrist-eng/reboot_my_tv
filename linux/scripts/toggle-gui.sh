#!/usr/bin/env bash
# ==============================================================================
# toggle-gui.sh — Bascule instantanee GUI (TV/Desktop) <-> Headless (24/24)
# Cible : Allwinner H616 (2 Gio RAM, ARM64)
# Usage : sudo toggle-gui.sh [gui|headless|toggle|status]
# ==============================================================================
set -euo pipefail

ACTION="${1:-toggle}"
DISPLAY_MANAGERS=("lightdm" "sddm" "gdm3" "lxdm" "greetd")

die() {
    printf '[ERREUR] %s\n' "$*" >&2
    exit 1
}

require_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        die "Ce script doit etre execute en root (ex: sudo $0 $ACTION)."
    fi
}

get_current_mode() {
    local default_target
    default_target="$(systemctl get-default 2>/dev/null || echo 'unknown')"
    if [[ "$default_target" == "graphical.target" ]]; then
        echo "gui"
    elif [[ "$default_target" == "multi-user.target" ]]; then
        echo "headless"
    else
        echo "unknown ($default_target)"
    fi
}

print_status() {
    local mode default_target active_gui mem_avail
    mode="$(get_current_mode)"
    default_target="$(systemctl get-default 2>/dev/null || echo 'inconnu')"
    if systemctl is-active --quiet graphical.target 2>/dev/null; then
        active_gui="actif"
    else
        active_gui="inactif"
    fi
    mem_avail="$(awk '/MemAvailable:/ {printf "%.0f MiB", $2/1024}' /proc/meminfo 2>/dev/null || echo 'n/a')"

    printf 'Mode par defaut  : %s (%s)\n' "$mode" "$default_target"
    printf 'graphical.target : %s\n' "$active_gui"
    printf 'RAM disponible   : %s\n' "$mem_avail"
}

switch_to_headless() {
    require_root
    printf '[INFO] Passage en mode HEADLESS (multi-user.target) pour fonctionnement 24/24...\n'
    systemctl set-default multi-user.target

    for dm in "${DISPLAY_MANAGERS[@]}"; do
        if systemctl is-active --quiet "${dm}.service" 2>/dev/null; then
            systemctl stop "${dm}.service" || true
        fi
    done

    systemctl isolate multi-user.target
    printf '[OK] Mode headless actif. SSH et services 24/24 conserves.\n'
    print_status
}

switch_to_gui() {
    require_root
    printf '[INFO] Passage en mode GUI (graphical.target)...\n'
    systemctl set-default graphical.target
    systemctl isolate graphical.target
    printf '[OK] Mode graphique actif.\n'
    print_status
}

case "$ACTION" in
    status)
        print_status
        ;;
    headless|off|cli|server)
        switch_to_headless
        ;;
    gui|on|desktop)
        switch_to_gui
        ;;
    toggle)
        current="$(get_current_mode)"
        if [[ "$current" == "gui" ]]; then
            switch_to_headless
        else
            switch_to_gui
        fi
        ;;
    -h|--help)
        cat <<'EOF'
Usage: toggle-gui.sh [gui|headless|toggle|status]

  gui       Active graphical.target (demarrage + bascule immediate)
  headless  Active multi-user.target (coupe l'interface, libere la RAM pour 24/24)
  toggle    Inverse le mode courant (par defaut)
  status    Affiche le mode courant et la RAM disponible
EOF
        ;;
    *)
        die "Action inconnue '$ACTION'. Utilisez : gui | headless | toggle | status"
        ;;
esac
