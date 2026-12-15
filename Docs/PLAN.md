# Plan directeur — Migration TV98 (Allwinner H616) vers Mini-PC Linux

> Légende : ✅ Terminé | 🔄 En cours | ⏳ Planifié | ⛔ Bloqué

## Jalon 0 — Socle sécurité, sauvegardes, Ghidra & DevOps CI
- ✅ Audit contextuel consolidé (`context_detaille.txt` v8 fait foi : H616, 2 Gio RAM, 16 Go eMMC, AXP1530+AXP806, U-Boot 2018.05 sans USB Host ni Ethernet, slot microSD `sdc0` présent).
- ✅ Wrapper ADB sécurisé [`tools/adb_box.ps1`](../tools/adb_box.ps1) : `-s` imposé, téléphone personnel (`<SERIAL_TELEPHONE_LOCAL>` via `tools/adb_local.json`) bloqué, vérification identité matérielle (`<SERIAL_BOX_LOCAL>` + `sun50iw9p1`), scan IP automatique, retry exponentiel, interdiction `adb kill-server`.
- ✅ Inventaire, vérification SHA-256 live et complétion des sauvegardes critiques (18/18 fichiers) dans 2 emplacements (volumes D: et C:), `backups/MANIFEST.json` sans secrets, `backups/RESTORE.md`.
- ✅ Installation autonome Ghidra 12.2 + JDK 25 portable (`D:\CODAGE\tools\ghidra` + `D:\CODAGE\tools\jdk-25`) et validation `analyzeHeadless`.
- ✅ Initialisation Git + GitHub Actions CI (`shellcheck`, `PSScriptAnalyzer`, audit sécurité dumps/secrets, tests émulation ARM64 QEMU) au vert.

## Étape 1 — Démarrage `1. USB → 2. SD → 3. eMMC` (sans toucher à TOC0/TOC1/Android)
- ✅ Analyse Ghidra 12.2 complète ([GHIDRA_UBOOT_ANALYSIS.md](GHIDRA_UBOOT_ANALYSIS.md)) :
  - Découverte `sunxi_secure=secure` (`TOC0.GLH` + `TOC1`) avec `sunxi_rotpk=0`.
  - Preuve exhaustive des 69 commandes U-Boot (`usb`/`booti`/`ext4load` absents ; `go`, `sunxi_flash`, `mmc`, `fatload` présents sans vérification AVB).
  - Extraction de l'ABI SMC BL31 exacte (`0x8000FF04` à `0x4A000B58`, bascule ARM32 → AArch64) et du format `env` (`CRC32` sur 128 Kio, `boot_recovery` one-shot anti-brick via `0x4A001E04(0)`).
- ✅ **Build Stage-2 validé au vert sur GitHub Actions (`run #48478083254`)** :
  - Trampoline ARM32 (`stage2/trampoline/`) + Mini-LinuxBoot AArch64 Linux 6.12.11 + DTB TV98 (`sun50i-h616-tv98.dtb`) + initramfs BusyBox/`kexec` → `stage2.bin` (~8,9 Mio ≤ 15,5 Mio).
  - 3 tests réels en émulation `qemu-system-aarch64` réussis : priorité 1 USB (`/dev/sda`) → priorité 2 SD (`/dev/mmcblk0`) → priorité 3 retour Android eMMC.
  - Générateur vérifié `env` U-Boot (`tools/build_env_img.py`) + image Phase 1 one-shot prête.
- ✅ **Build image clé USB Debian 12 ARM64 validé au vert (`run #48490164792`)** :
  - Tous les correctifs V1 de l'audit appliqués (H4, H7, H9–H14, H16–H17) + étape bloquante `Validate` passée (100 % vert : `config-*`, `lsinitramfs`, `fsck.vfat`, `e2fsck`, `blkid`, `visudo`, `multi-user.target`, zéro clé SSH / secret).
  - Image téléchargée et vérifiée SHA-256 en local (`297 Mo` compressée, `TV98ROOT` 1,1 Go / 2,2 Go, extension auto sur 14,65 Go).
  - 178 firmwares Wi-Fi SeekWave (`/vendor/etc/firmware/`) sauvegardés localement hors Git.
- ⏳ **Étape 2 — Premier essai sans risque sur la box (confirmation requise avant écriture `empty` + `env`)** :
  - Phase 1 : écriture dans `empty` (`p14`) + `boot_recovery` uniquement (`adb reboot recovery`, un seul essai réversible par simple redémarrage secteur).
  - Phase 2 : activation dans `bootcmd` une fois le démarrage Linux sur ta clé USB validé en réel.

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
