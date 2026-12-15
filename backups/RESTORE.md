# Procédure de restauration Android stock — TV98 (Allwinner H616 / sun50iw9p1)

> **Règle d'or :** Ne jamais flasher ni écrire sur l'eMMC sans avoir vérifié les empreintes SHA-256 dans `MANIFEST.json` et sans validation explicite avant chaque écriture critique.

## 1. Emplacements des sauvegardes

Les dumps binaires (exclus de Git pour protéger serial, MAC et clés DRM) sont stockés à l'identique dans **2 emplacements sur 2 volumes distincts**, plus les originaux intacts dans `C:\platform-tools\` :

1. **Emplacement principal (Volume D:)** : `D:\CODAGE\reboot_my_tv\backups\tv98_stock\`
2. **Emplacement miroir (Volume C:)** : `C:\Users\jojo\Backups\reboot_my_tv\tv98_stock\`
3. **Originaux historiques (lecture seule)** : `C:\platform-tools\tv98-*.img`

Le manifeste public sans secret est suivi dans Git : `backups/MANIFEST.json`.

## 2. Vérification d'intégrité avant toute restauration

Avant de restaurer quoi que ce soit, vérifier les SHA-256 locaux contre `MANIFEST.json` :

```powershell
$manifest = Get-Content -Raw "D:\CODAGE\reboot_my_tv\backups\MANIFEST.json" | ConvertFrom-Json
$backupDir = "D:\CODAGE\reboot_my_tv\backups\tv98_stock"
foreach ($f in $manifest.files) {
    $p = Join-Path $backupDir $f.filename
    $actual = (Get-FileHash -Path $p -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($actual -ne $f.sha256) {
        throw "CORRUPTION DETECTEE sur $($f.filename) !"
    }
    Write-Host "OK : $($f.filename)"
}
```

## 3. Prérequis selon l'état de la box

- **Règle ADB absolue :** Toujours passer par `tools\adb_box.ps1` (ne jamais cibler le téléphone `<SERIAL_TELEPHONE_LOCAL>` ni lancer `adb kill-server`).
- **Si `super` (`mmcblk0p4`, 2 Gio) doit être touché :** exécuter d'abord `.\tools\backup_partitions.ps1 -IncludeSuper` avant toute opération sur l'eMMC.

---

## 4. Scénario A — Restauration depuis Android / ADB root (box encore accessible en ADB)

Utilisable si une partition secondaire (`env`, `boot`, `recovery`, `misc`, `vbmeta*`, `private`, `Reserve0`) a été modifiée mais Android démarre toujours.

1. Vérifier la connexion et l'identité de la box :
   ```powershell
   .\tools\adb_box.ps1 -CheckOnly
   ```
2. Pousser l'image vérifiée vers `/data/local/tmp/` (ou streamer via `adb push`) :
   ```powershell
   .\tools\adb_box.ps1 push "D:\CODAGE\reboot_my_tv\backups\tv98_stock\tv98-boot.img" /data/local/tmp/restore.img
   ```
3. Vérifier le SHA-256 sur la box avant écriture :
   ```powershell
   .\tools\adb_box.ps1 shell "su 0 sha256sum /data/local/tmp/restore.img"
   ```
4. Écrire sur la partition cible (exemple : `boot` = `/dev/block/by-name/boot`) puis synchroniser :
   ```powershell
   .\tools\adb_box.ps1 shell "su 0 sh -c 'dd if=/data/local/tmp/restore.img of=/dev/block/by-name/boot bs=1048576 conv=fsync && sync'"
   ```
5. Re-vérifier le SHA-256 directement depuis la partition écrite :
   ```powershell
   .\tools\adb_box.ps1 shell "su 0 sha256sum /dev/block/by-name/boot"
   ```
6. Nettoyer et redémarrer :
   ```powershell
   .\tools\adb_box.ps1 shell "su 0 rm -f /data/local/tmp/restore.img"
   .\tools\adb_box.ps1 reboot
   ```

### Cas particulier : restauration de la zone preboot (0–36 Mio) et GPT

> ⚠️ **CRITIQUE** : `tv98-preboot-clean.img` contient la table GPT primaire + `boot0`/SPL + BL31 + U-Boot. Ne restaurer qu'en cas de corruption avérée de U-Boot ou de la table GPT.

```powershell
# Zone brute 0..36 MiB (secteurs 0..73727)
.\tools\adb_box.ps1 shell "su 0 sh -c 'dd if=/data/local/tmp/tv98-preboot-clean.img of=/dev/block/mmcblk0 bs=1048576 conv=fsync && sync'"
# Backup GPT (34 derniers secteurs, offset 30777310)
.\tools\adb_box.ps1 shell "su 0 sh -c 'dd if=/data/local/tmp/tv98-gpt-backup.img of=/dev/block/mmcblk0 bs=512 seek=30777310 conv=fsync && sync'"
```

### Cas particulier : `mmcblk0boot0` / `mmcblk0boot1` (write-protect `force_ro=1`)

Ces deux partitions matérielles de 4 Mio sont protégées en écriture (`force_ro=1`) et identiques. Elles ne devraient jamais être modifiées. Si une restauration était indispensable :

```powershell
.\tools\adb_box.ps1 shell "su 0 sh -c 'echo 0 > /sys/block/mmcblk0boot0/force_ro && dd if=/data/local/tmp/tv98-boot0.img of=/dev/block/mmcblk0boot0 bs=1048576 conv=fsync && echo 1 > /sys/block/mmcblk0boot0/force_ro && sync'"
```

---

## 5. Scénario B — Restauration depuis un Linux booté sur carte microSD (Android ne démarre plus)

Méthode la plus sûre en cas de mauvais `boot`/`env`/`vbmeta` sur l'eMMC :

1. Insérer une carte microSD bootable Linux (Armbian H616) dans le slot `sdc0` et démarrer la box.
2. Identifier l'eMMC sous Linux (en général `/dev/mmcblk2` lorsque la microSD est `/dev/mmcblk0`, vérifier avec `lsblk -o NAME,SIZE,MODEL`).
3. Copier les sauvegardes vérifiées (`tv98_stock/`) via SCP/SFTP ou clé USB.
4. Restaurer les partitions ciblées avec `dd ... conv=fsync`, vérifier `sha256sum`, exécuter `sync`, éteindre (`poweroff`), retirer la microSD et rallumer la box.

---

## 6. Scénario C — Débrickage bas niveau via mode FEL (USB OTG) ou Fastboot

Si même U-Boot sur eMMC ne démarre plus :

1. **Entrer en mode FEL (Allwinner USB Device `1f3a:efe8`)** :
   - Débrancher l'alimentation, relier le port USB OTG (`5100000`) au PC avec un câble USB-A vers USB-A.
   - Maintenir le bouton reset (dans la prise AV/CVBS) ou déclencher `ir-efex` à la mise sous tension.
   - Vérifier la détection avec `xfel version` (sous Windows, installer le pilote WinUSB via Zadig pour `1f3a:efe8`).
2. **Démarrer un U-Boot en RAM via XFEL** :
   - Charger SPL + BL31 + U-Boot en RAM via `xfel` (ou démarrer directement une image Linux initramfs de secours en RAM / microSD).
   - Depuis le U-Boot en RAM, exposer l'eMMC en USB Mass Storage (`ums 0 mmc 2`) ou `fastboot`, puis restaurer `tv98-preboot-clean.img` et les partitions de `MANIFEST.json`.
3. **Via Fastboot (si U-Boot répond encore)** :
   - U-Boot 2018.05 supporte `fastboot flash` (y compris format SPARSE) pour `bootloader`, `env`, `boot`, `recovery`, `vbmeta`, `misc`, `super`.

---

## 7. Tableau de correspondance des partitions eMMC (`mmcblk0`)

| Partition | Nom Android | Secteur début | Taille | Sauvegardée |
|---|---|---:|---:|---|
| Zone brute | `preboot-clean` (GPT+SPL+BL31+UBoot) | 0 | 36 Mio | ✅ |
| `mmcblk0boot0` | `boot0` (HW boot, `force_ro=1`) | 0 | 4 Mio | ✅ |
| `mmcblk0boot1` | `boot1` (HW boot, `force_ro=1`) | 0 | 4 Mio | ✅ |
| `mmcblk0p1` | `bootloader` (legacy) | 73 728 | 32 Mio | ✅ |
| `mmcblk0p2` | `env` (env U-Boot) | 139 264 | 16 Mio | ✅ |
| `mmcblk0p3` | `boot` (kernel+ramdisk) | 172 032 | 32 Mio | ✅ |
| `mmcblk0p4` | `super` (system/vendor/product) | 237 568 | 2 Gio | ⏳ (avant écriture eMMC) |
| `mmcblk0p5` | `misc` (flags boot/recovery) | 4 431 872 | 16 Mio | ✅ |
| `mmcblk0p6` | `recovery` | 4 464 640 | 32 Mio | ✅ |
| `mmcblk0p7` | `cache` | 4 530 176 | 1 Gio | ➖ (recréable) |
| `mmcblk0p8` | `vbmeta` | 6 627 328 | 16 Mio | ✅ |
| `mmcblk0p9` | `vbmeta_system` | 6 660 096 | 16 Mio | ✅ |
| `mmcblk0p10` | `vbmeta_vendor` | 6 692 864 | 16 Mio | ✅ |
| `mmcblk0p11` | `metadata` | 6 725 632 | 16 Mio | ✅ |
| `mmcblk0p12` | `private` (MAC/calibration/clés) | 6 758 400 | 16 Mio | ✅ |
| `mmcblk0p13` | `frp` | 6 791 168 | 512 Kio | ✅ |
| `mmcblk0p14` | `empty` | 6 792 192 | 15,5 Mio | ➖ (vide) |
| `mmcblk0p15` | `media_data` | 6 823 936 | 16 Mio | ✅ |
| `mmcblk0p16` | `Reserve0` | 6 856 704 | 16 Mio | ✅ |
| `mmcblk0p17` | `UDISK` (userdata) | 6 889 472 | ~11,4 Gio | ➖ (recréable) |
| Fin eMMC | `gpt-backup` (34 secteurs) | 30 777 310 | 17 Kio | ✅ |
