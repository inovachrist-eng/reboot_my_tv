# Plan directeur — Migration TV98 (Allwinner H616) vers Mini-PC Linux

> Légende : ✅ Terminé | 🔄 En cours | ⏳ Planifié | ⛔ Bloqué

## Jalon 0 — Socle sécurité, sauvegardes, Ghidra & DevOps CI
- ✅ Audit contextuel consolidé (`context_detaille.txt` v8 fait foi : H616, 2 Gio RAM, 16 Go eMMC, AXP1530+AXP806, U-Boot 2018.05 sans USB Host ni Ethernet, slot microSD `sdc0` présent).
- ✅ Wrapper ADB sécurisé [`tools/adb_box.ps1`](../tools/adb_box.ps1) : `-s` imposé, téléphone personnel (`V4O7FQ7XKNYLKRO7`) bloqué, vérification identité matérielle (`CS123458203` + `sun50iw9p1`), scan IP automatique, retry exponentiel, interdiction `adb kill-server`.
- ✅ Inventaire, vérification SHA-256 live et complétion des sauvegardes critiques (18/18 fichiers) dans 2 emplacements (volumes D: et C:), `backups/MANIFEST.json` sans secrets, `backups/RESTORE.md`.
- ✅ Installation autonome Ghidra 12.2 + JDK 25 portable (`D:\CODAGE\tools\ghidra` + `D:\CODAGE\tools\jdk-25`) et validation `analyzeHeadless`.
- ✅ Initialisation Git + GitHub Actions CI (`shellcheck`, `PSScriptAnalyzer`, audit sécurité dumps/secrets, tests émulation ARM64 QEMU) au vert.

## Jalon 1 — Bootloader Stage-2 multi-média (`1. USB → 2. SD → 3. eMMC`, sans toucher à TOC0/TOC1/Android)
- ✅ Reverse engineering Ghidra 12.2 complet ([GHIDRA_UBOOT_ANALYSIS.md](GHIDRA_UBOOT_ANALYSIS.md)) :
  - Découverte `sunxi_secure=secure` (`TOC0.GLH` + `TOC1`) avec `sunxi_rotpk=0`.
  - Preuve exhaustive des 69 commandes U-Boot (`usb`/`booti`/`ext4load` absents ; `go`, `sunxi_flash`, `mmc`, `fatload` présents sans vérification AVB).
  - Extraction de l'ABI SMC BL31 exacte (`0x8000FF04` à `0x4A000B58`, bascule ARM32 → AArch64) et du format `env` (`CRC32` sur 128 Kio, `boot_recovery` one-shot anti-brick via `0x4A001E04(0)`).
- 🔄 **Jalon 1B — Construction en CI GitHub Actions (sans écriture eMMC)** :
  - Trampoline ARM32 position-indépendant (détection présence USB/SD + bascule SMC `0x8000FF04`).
  - Mini-LinuxBoot AArch64 H616 (`Image` mainline + DTB TV98 + initramfs `kexec` appliquant `1. USB → 2. SD → 3. eMMC`), taille ≤ 14 Mio pour tenir dans `empty` (`mmcblk0p14`).
  - Script de préparation clé USB Linux ARM64 (partition boot + rootfs Debian/Armbian).
  - Tests automatisés en émulation QEMU `aarch64` dans GitHub Actions.
- ⏳ **Jalon 1C — Test réel anti-brick (confirmation utilisateur requise avant écriture `empty` + `env`)** :
  - Phase 1 : écriture dans `empty` (`p14`) + `boot_recovery` uniquement (`adb reboot recovery`, one-shot réversible par simple reboot secteur).
  - Phase 2 : promotion dans `bootcmd` une fois le boot clé USB validé.

## Jalon 2 — Adaptation matérielle Linux (Kernel + DTB TV98 H616)
- ⏳ Comparaison `tv98-running.dtb` vs DTB mainline Allwinner H616 (`sun50i-h616-*`).
- ⏳ Vérification matérielle des points ouverts : bus I2C AXP806, Ethernet 100M RMII (AC200), HDMI 1080p60 + audio, USB Host (VBUS PH8), Wi-Fi SDIO SV6160 / `skw_sdio` (extraction firmware si besoin).
- ⏳ Pipeline CI de génération/validation rootfs ARM64 en émulation (`qemu-user-static` + chroot).

## Jalon 3 — Interface graphique TV fluide & mode Headless 24/24
- ⏳ Configuration interface légère optimisée 2 Gio RAM (XFCE minimal ou Labwc/Openbox, zram, polices/DPI lisibles sur TV, clavier/souris + télécommande IR si souhaité).
- ⏳ Intégration et tests de [`linux/scripts/toggle-gui.sh`](../linux/scripts/toggle-gui.sh) (`graphical.target` ⇄ `multi-user.target`) : bascule en 1 commande / 1 raccourci.
- ⏳ Déploiement durcissement 24/24 : SSH clés uniquement, services systemd `Restart=always` (`tv98-worker@.service`), watchdog matériel, `journald` persistant borné, reconnexion réseau auto (`network-autoreconnect.timer`), pare-feu.

## Jalon 4 — Validation complète & option installation eMMC
- ⏳ Tests d'endurance (mode 24/24 headless + bascule GUI + reprise après coupure secteur/réseau).
- ⏳ Décision utilisateur (confirmation explicite requise) : exploitation définitive sur microSD (dual-boot sûr) OU migration sur eMMC après backup complet `super` (`backup_partitions.ps1 -IncludeSuper`).
- ⏳ Release finale et tag `stable-YYYYMMDD`.
