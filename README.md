# reboot_my_tv — Migration TV98 (Allwinner H616) vers Mini-PC Linux

Migration d'une box Android TV **TV98** (SoC **Allwinner H616 / `sun50iw9p1`**, 4× Cortex-A53, 2 Gio RAM, 16 Go eMMC) vers un mini-PC Linux polyvalent :

- **Mode GUI fluide** (TV 1080p60 + clavier/souris)
- **Mode Headless 24/24** activable en une commande (`toggle-gui.sh`) pour exécuter des scripts en continu

## Règles de sécurité

- **Wrapper ADB obligatoire** : [`tools/adb_box.ps1`](tools/adb_box.ps1) impose `-s <ip:port>`, vérifie l'identité matérielle de la box (`sun50iw9p1`) et bloque tout autre appareil ADB.
- **Zéro secret ni dump binaire dans Git** : seuls le manifeste public [`backups/MANIFEST.json`](backups/MANIFEST.json) et la procédure [`backups/RESTORE.md`](backups/RESTORE.md) sont versionnés. Les images de partitions sont conservées hors Git dans deux emplacements locaux distincts.
- **Stratégie non destructive** : boot externe prioritaire (carte microSD sur `sdc0`) avant toute décision sur l'eMMC.

## Structure du dépôt

- [`Docs/`](Docs/) : source de vérité technique (`context_detaille.txt`, `context_simple.txt`, `PLAN.md`, `CHANGELOG.md`)
- [`tools/`](tools/) : outillage PowerShell Windows (`adb_box.ps1`, `backup_partitions.ps1`, `ghidra_headless.ps1`)
- [`backups/`](backups/) : manifeste d'intégrité (`MANIFEST.json`) et guide de restauration stock (`RESTORE.md`)
- [`linux/`](linux/) : scripts (`toggle-gui.sh`, `network-autoreconnect.sh`) et configurations systemd/SSH/watchdog/journald
- [`.github/workflows/ci.yml`](.github/workflows/ci.yml) : CI (ShellCheck, PSScriptAnalyzer, audit sécurité, tests émulation ARM64 QEMU)
