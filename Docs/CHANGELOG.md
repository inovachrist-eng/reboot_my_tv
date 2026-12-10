# Changelog — reboot_my_tv

## [Unreleased] — 2026-12-10 (Jalon 1A — Reverse Engineering Ghidra 12.2)

### Ajouté
- Rapport technique complet [`Docs/GHIDRA_UBOOT_ANALYSIS.md`](GHIDRA_UBOOT_ANALYSIS.md) :
  - Découverte critique : `sunxi_secure=secure` (`TOC0.GLH` + `TOC1`), `sunxi_rotpk=0`.
  - Preuve exhaustive de la table des 69 commandes U-Boot (`0x4A0E327C`–`0x4A0E3A40`) : `usb`/`booti`/`ext4load` absents, `go` (`0x4A007120`) et `sunxi_flash` (`0x4A00B4E4`) non signés.
  - ABI SMC BL31 exacte (`0x8000FF04` à `0x4A000B58`) pour basculer ARM32 → AArch64.
  - Vérification `tv98-env.img` : CRC32 standard sur 128 Kio (`0x20000`), mécanisme one-shot anti-brick `boot_recovery` (`0x4A001E04(0)`).
  - Conception de l'architecture chaînée Stage-2 dans `empty` (`mmcblk0p14`) pour booter `1. USB → 2. SD → 3. eMMC` sans toucher `TOC0`/`TOC1`/Android.
- Scripts d'analyse lecture seule : `tools/analyze_firmware.py`, `tools/parse_dtb_hw.py`, `tools/ghidra_scripts/*.java`.

## [stable-20261210] — 2026-12-10 (Jalon 0)

### Ajouté
- Wrapper ADB sécurisé [`tools/adb_box.ps1`](../tools/adb_box.ps1) :
  - Impose `-s <ip:port>` et bloque le téléphone personnel (`V4O7FQ7XKNYLKRO7`).
  - Vérifie l'identité matérielle de la box (`ro.serialno=CS123458203`, `sun50iw9p1` / `allwinner,h616`).
  - Gère la découverte réseau TCP:5555, les tentatives avec délai croissant et interdit `adb kill-server`.
- Script d'inventaire et de sauvegarde vérifiée [`tools/backup_partitions.ps1`](../tools/backup_partitions.ps1) avec double stockage (volumes D: et C:) et génération de `backups/MANIFEST.json` sans données sensibles.
- Procédure de retour arrière Android stock [`backups/RESTORE.md`](../backups/RESTORE.md) (ADB, Linux microSD, FEL/Fastboot).
- Socle Linux 24/24 + GUI :
  - [`linux/scripts/toggle-gui.sh`](../linux/scripts/toggle-gui.sh) (`graphical.target` ⇄ `multi-user.target`).
  - [`linux/scripts/network-autoreconnect.sh`](../linux/scripts/network-autoreconnect.sh) + unités systemd (`network-autoreconnect.service`/`.timer`).
  - [`linux/config/sshd_config.d/99-hardened.conf`](../linux/config/sshd_config.d/99-hardened.conf), [`journald.conf.d/99-persistent.conf`](../linux/config/journald.conf.d/99-persistent.conf), [`system.conf.d/99-watchdog.conf`](../linux/config/system.conf.d/99-watchdog.conf), [`tv98-worker@.service`](../linux/config/systemd/tv98-worker@.service).
- CI GitHub Actions [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) : ShellCheck, PSScriptAnalyzer, audit sécurité dépôt/manifest, tests émulation ARM64 QEMU.
- Installation autonome Ghidra 12.2 + JDK 25 portable dans `D:\CODAGE\tools\` (`tools/ghidra_headless.ps1`).
- Documentation projet : `Docs/PLAN.md`, `Docs/CHANGELOG.md`, `.gitignore`, `.gitattributes`.
