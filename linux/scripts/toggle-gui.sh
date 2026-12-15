#!/usr/bin/env bash
# ==============================================================================
# toggle-gui.sh — Wrapper retro-compatible autour de `tv-ctl`
# Usage : sudo toggle-gui.sh [gui|headless|toggle|status]
# ==============================================================================
set -euo pipefail

ACTION="${1:-toggle}"

case "$ACTION" in
    status)
        exec /usr/local/bin/tv status
        ;;
    headless|off|cli|server)
        exec /usr/local/sbin/tv-ctl cli
        ;;
    gui|on|desktop)
        exec /usr/local/sbin/tv-ctl gui
        ;;
    toggle)
        if systemctl is-active --quiet lightdm.service 2>/dev/null; then
            exec /usr/local/sbin/tv-ctl cli
        else
            exec /usr/local/sbin/tv-ctl gui
        fi
        ;;
    -h|--help)
        exec /usr/local/bin/tv help
        ;;
    *)
        printf '[ERREUR] Action inconnue : %s (gui|headless|toggle|status)\n' "$ACTION" >&2
        exit 1
        ;;
esac
