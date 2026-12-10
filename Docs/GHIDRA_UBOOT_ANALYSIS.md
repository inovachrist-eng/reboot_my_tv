# Analyse Ghidra 12.2 — Chaîne de boot TV98 (Allwinner H616) & Architecture `1. USB → 2. SD → 3. eMMC`

> Date : 2026-12-10 | Outils : Ghidra 12.2 Headless (JDK 25) + analyse statique `tv98-preboot-clean.img`, `tv98-env.img`, `tv98-boot.img`, `tv98-vbmeta.img`, `/proc/config.gz`, `/sys/class/sunxi_info/sys_info`.

---

## 1. Découverte critique : Secure Boot `TOC0`/`TOC1` actif (`sunxi_rotpk = 0`)

- `/sys/class/sunxi_info/sys_info` :
  - `sunxi_platform = sun50iw9`
  - **`sunxi_secure = secure`**
  - **`sunxi_rotpk = 0`** (`key_info = 00000000`)
- Structure exacte de `tv98-preboot-clean.img` (0–36 Mio) :
  - `0x2000` (secteur 16) et `0x40000` (secteur 512) : **`TOC0.GLH`** (`sboot`, 94 208 o, `run_addr=0x00020480`) + certificat X.509 (`nist0`). Aucun `eGON.BT0` bootable en début d'eMMC.
  - `0xC00000` (12 Mio, copie 1) et `0x1004000` (copie 2) : **`TOC1` (`sunxi-secure`, `magic=0x89119800`)**, 13 items :
    - `[0] rootkey` (4 036 o, `Internet Widgits Pty Ltd`, `250423130018Z`)
    - `[2] monitor` (BL31 AArch64, 103 120 o, **`run_addr = 0x48000000`**)
    - `[4] optee` (OP-TEE, 188 424 o, **`run_addr = 0x48600000`**)
    - **`[6] u-boot` (ARMv7 Thumb-2, 1 032 192 o, `run_addr = 0x4A000000`)**
    - `[7..9]` certificats SHA-256 pour `boot`, `vbmeta`, `recovery` (`boot` hash = `C5FE2C28...` = SHA-256 exact de `tv98-boot.img`)
    - `[10] dtbo` (4 544 o), `[11] dtb` (129 536 o), `[12] board-cfg` (1 024 o).
- **Conséquence majeure** : flasher un U-Boot/Armbian standard non signé (`eGON.BT0`) sur l'eMMC ou une SD serait rejeté par le BootROM en mode `secure` (sauf encapsulation `sunxi_toc0`). Conserver `TOC0` + `TOC1` 100 % stock élimine ce risque.

---

## 2. Preuves Ghidra 12.2 sur U-Boot stock (`0x4A000000`, ARM32 Thumb-2)

### 2.1 Table exhaustive des commandes (`_u_boot_list_2_cmd_*`, `0x4A0E327C`–`0x4A0E3A40`, stride `0x1C`)
**69 commandes enregistrées** :
- **ABSENTES (preuve définitive)** : `usb`, `booti`, `ext4load`.
- **PRÉSENTES et utilisables** : `go` (`0x4A007121`), `bootm` (`0x4A00716D`), `sunxi_flash` (`0x4A00B4E5`), `mmc` (`0x4A009B99`), `sunxi_card0_probe` (`0x4A00A609`), `fatload`/`fatls`/`fatwrite`, `fdt`, `source`, `env`/`setenv`/`saveenv`/`run`, `fastboot`, `efex`, `sunxi_fel`.

### 2.2 Décompilation des fonctions critiques
1. **`do_bootm` (`0x4A00716C`) → `bootm_verify_hook` (`0x4A0067F4`)** :
   - Vérifie systématiquement la signature AVB / TOC1 avant de lancer un noyau Android via `bootm`.
2. **`do_sunxi_flash` (`0x4A00B4E4`)** :
   - Lit n'importe quelle partition GPT par nom (`sunxi_flash read <ram_addr> <part_name> [size]`), **sans aucune vérification de signature ni AVB**.
3. **`do_go` (`0x4A007120`) → `do_go_exec` (`0x4A007118`)** :
   - Saute directement en ARM32 à l'adresse RAM fournie (`(*addr)(argc, argv)`), **sans aucune vérification de signature ni AVB**, et **rend la main proprement à `bootcmd`** si le code exécuté retourne (`bx lr`).
4. **Saut ARM32 → AArch64 via BL31 (`boot_jump_linux` @ `0x4A001474`)** :
   - Nettoie périphériques (`0x4A0029E4`) + désactive caches/MMU (`0x4A000C7C`).
   - Appelle **`0x4A000B58`** (`push {r4-r12, lr}; smc #0; pop {r4-r12, pc}`) avec :
     - `r0 = 0x8000FF04` (`ARM_SVC_RUNNSOS` dans BL31)
     - `r1 = kernel_entry` (point d'entrée 64 bits AArch64)
     - `r2 = dtb_addr` (adresse du Device Tree en RAM, ex. `0x44000000`)
     - `r3 = 1` (flag AArch64)
5. **Environnement `env` (`mmcblk0p2`) & `bootcmd` (`0x4A0034D8`, `0x4A003350`)** :
   - Partition `env` **non signée** : intégrité par simple **CRC32 sur 128 Kio (`0x20000`)**, vérifié exact (`0x01CB047D` sur `tv98-env.img`).
   - Au démarrage, U-Boot lit `bootcmd`, remplace `setargs_nand` par `setargs_mmc`, puis `misc_bootcmd_handler` (`0x4A003350`) lit le flag RTC (`0x4A001E28`) et **l'efface immédiatement à `0` (`0x4A001E04(0)`)** avant de substituer `boot_normal` par `boot_recovery` en cas de `reboot recovery`.
6. **Noyau Android stock (`/proc/config.gz`)** :
   - `CONFIG_KEXEC` est absent du noyau 4.9.170 (`CONFIG_USB_EHCI_HCD=y`, `CONFIG_USB_STORAGE=y`, `CONFIG_MMC_SUNXI=y` présents).

---

## 3. Architecture retenue : Chaînage Stage-2 `1. USB → 2. SD → 3. eMMC` (anti-brick)

### Principe
Conserver **`TOC0` (`sboot`), `TOC1` (BL31/OP-TEE/U-Boot stock) et tout Android 100 % intacts**. Loger le Stage-2 dans la partition inutilisée **`empty` (`mmcblk0p14`, 15,5 Mio)** et le lancer via `sunxi_flash read 42000000 empty; go 42000000`.

```text
BootROM (TOC0 stock) → sboot (DRAM stock) → BL31 + U-Boot 2018.05 stock
  ↓
env (mmcblk0p2) : sunxi_flash read 42000000 empty; go 42000000; run setargs_mmc boot_normal
  ↓
[Stage-2 dans 'empty' (mmcblk0p14, 15.5 MiB)]
  ├─ 2A. Trampoline ARM32 (~2 Kio) :
  │    • Active VBUS USB (PH8) + EHCI0..3, sonde présence physique USB (CCS) ou microSD (sdc0)
  │    • Si AUCUN média USB/SD inséré → retour immédiat (bx lr) à U-Boot stock
  │        └─> Android stock démarre intact (AVB green, ~100 ms d'overhead)
  │    • Si USB ou SD détecté → disable caches/MMU + SMC 0x8000FF04 → lance 2B en AArch64
  │
  └─ 2B. Mini-LinuxBoot AArch64 (~8–10 Mio, noyau mainline H616 + initramfs kexec) :
       1. USB (/dev/sd*)    → si Linux présent (/boot/extlinux/extlinux.conf ou Image) → boot Linux USB
       2. SD  (sdc0)        → si Linux présent → boot Linux SD
       3. eMMC (fallback)   → si média non bootable → reboot propre avec bypass vers Android stock
```

### Protocole de validation anti-brick en 2 phases
- **Phase 1 (One-Shot via `boot_recovery` — zéro risque pour le démarrage normal)** :
  - Écriture de Stage-2 dans `empty` (`p14`, partition inutilisée).
  - Modification **uniquement de `boot_recovery`** dans `env` (`bootcmd` et `boot_normal` restent 100 % stock).
  - Test déclenché manuellement par `adb_box.ps1 reboot recovery`. Comme `0x4A001E04(0)` efface le flag RTC avant l'exécution, un simple redémarrage électrique renvoie instantanément sur Android stock en cas d'échec.
- **Phase 2 (Promotion en `bootcmd`)** :
  - Uniquement après validation réelle du boot Linux sur clé USB + retour propre sur Android stock.
