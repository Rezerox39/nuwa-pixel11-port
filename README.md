# nuwa-pixel11-port

Porting **Google Pixel 11 Pro Beta (Android 17 QPR3 Beta 6, `DP11.261109.014`)** `system`, `system_ext`, and `product` partitions over **Xiaomi 13 Pro (`nuwa`, Snapdragon 8 Gen 2 / SM8550)** **HyperOS 3.0** vendor base.

> **Slot Safety Guarantee**
> - **Protected lifeline (Slot B / `_b`):** Working unofficial PixelOS (Android 16). **NEVER** flash, erase, resize, or modify any `*_b` partition.
> - **Experimental test bench (Slot A / `_a`):** All fastboot commands target `*_a` only.
> - **Forbidden partitions:** `userdata`, `persist`, `modem`, `efs`, `modemst1`, `modemst2`, `fsg`, `fsc` are never touched automatically.
> - **Instant rollback:**
>   ```bash
>   ./scripts/05_rollback_b.sh
>   # Equivalent to: fastboot --set-active=b && fastboot reboot
>   ```

## Repository Layout

```text
nuwa-pixel11-port/
├── .gitignore
├── README.md
├── config/
│   └── nuwa.env              # slot settings, partition targets, build metadata
├── scripts/
│   ├── 01_check_device.sh    # adb/fastbootd check, verify slot B active, dump super sizes
│   ├── 02_unpack_pixel.sh    # payload-dumper-go for system, system_ext, product only
│   ├── 03_patch_pixel.sh     # unpack EROFS -> patch -> repack sparse EROFS into out/
│   ├── 04_flash_slot_a.sh    # strict *_a flashing + confirmation + rollback instructions
│   └── 05_rollback_b.sh      # one-command switch back to Slot B
├── overlays/                 # RRO configs/APKs (1440x3200, cutout, 120Hz LTPO, brightness)
├── props/
│   └── build_prop_patch.txt  # ro.product.vendor.*, safe ro.vndk.version, permissive SELinux flag
├── sepolicy/                 # cil / te patches collected after first boot logcat
├── work/                     # gitignored: OTA zips, raw imgs, unpacked trees
├── out/                      # gitignored: final patched system/system_ext/product imgs
└── logs/                     # gitignored: adb logcat / dmesg / ramoops captures
```

## Host Tooling Requirements

On Arch / CachyOS:

```bash
# Installed & verified on this host:
# adb, fastboot, git, mkfs.erofs, fsck.erofs, dump.erofs, lpunpack, lpmake, img2simg, simg2img

# Missing tools (install before GitHub push & OTA extraction):
sudo pacman -S github-cli
# payload-dumper-go (via AUR helper):
paru -S payload-dumper-go   # or: yay -S payload-dumper-go
```

## GitHub Authentication (Never Commit Tokens)

Export your token in your terminal before running `gh`:

```bash
export GH_TOKEN="your_github_personal_access_token_here"
echo "$GH_TOKEN" | gh auth login --with-token
gh auth setup-git
gh repo create nuwa-pixel11-port --private --source=. --remote=origin --push
```

## Bring-Up Workflow

### 1. Stage Input Files (gitignored)

Place the required images inside `work/`:

- `work/pixel11-ota.zip` — Pixel 11 Pro Beta (`DP11.261109.014`) full OTA zip
- `work/nuwa_base/` — HyperOS 3.0 `nuwa` stock GKI base images:
  - `boot.img`
  - `init_boot.img`
  - `vendor_boot.img`
  - `dtbo.img`
  - `vendor.img`
  - `odm.img`
  - `vendor_dlkm.img`

### 2. Inspect Device & Verify Slot B Active

```bash
./scripts/01_check_device.sh
# For dynamic super/partition sizes, run in fastbootd:
adb reboot fastboot
./scripts/01_check_device.sh
```

### 3. Extract Pixel Partitions Only (`system`, `system_ext`, `product`)

```bash
./scripts/02_unpack_pixel.sh --dry-run
./scripts/02_unpack_pixel.sh
```

### 4. Patch & Repack Sparse EROFS Images

```bash
./scripts/03_patch_pixel.sh --dry-run
./scripts/03_patch_pixel.sh
```

Outputs:
- `out/system.img`
- `out/system_ext.img`
- `out/product.img`

### 5. Flash Slot A (`*_a` ONLY)

Review the dry-run plan first:

```bash
./scripts/04_flash_slot_a.sh --dry-run
```

When ready (in fastbootd), run and type `YES-FLASH-SLOT-A` when prompted:

```bash
./scripts/04_flash_slot_a.sh
```

### 6. Capture First-Boot Logs

Leave `logcat` running as Slot A boots:

```bash
adb logcat -b all > logs/bootlog.txt
```

Useful diagnostics:

```bash
grep "avc: denied" logs/bootlog.txt | sort -u > logs/avc_denials.txt
adb shell dmesg > logs/dmesg.txt
```

### 7. Roll Back to Slot B (PixelOS Lifeline)

If Slot A bootloops or hangs on the Google logo, enter bootloader/fastboot mode and run:

```bash
./scripts/05_rollback_b.sh
```
