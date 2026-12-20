#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=../config/nuwa.env
source "${REPO_ROOT}/config/nuwa.env"

DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=true
fi

log() { printf '[10_build_ramboot] %s\n' "$*"; }
die() { printf '[10_build_ramboot] ERROR: %s\n' "$*" >&2; exit 1; }

# Prefer matching Android 17 base pulled from Slot A (work/nuwa_a17_base) if present
if [[ -d "${REPO_ROOT}/${WORK_DIR}/nuwa_a17_base" ]]; then
  BASE_ABS="${REPO_ROOT}/${WORK_DIR}/nuwa_a17_base"
else
  BASE_ABS="${REPO_ROOT}/${NUWA_BASE_DIR}"
fi
OUT_ABS="${REPO_ROOT}/${OUT_DIR}"
WORK_RB="${REPO_ROOT}/${WORK_DIR}/ramboot_build"
OUT_IMG="${OUT_ABS}/pixel11-ramboot.img"

if $DRY_RUN; then
  log "=== DRY-RUN MODE ==="
  log "Would compile logger/drm_log and logger/ramboot_init (static AArch64)."
  log "Would merge HyperOS 3.0 kernel (boot.img) + dtb/vendor_ramdisk00 (vendor_boot.img) + init_boot ramdisk -> ${OUT_IMG} (header v2 for fastboot boot)."
  log "Would strip AVB/avb_keys from first_stage_ramdisk/fstab.qcom and set androidboot.selinux=permissive."
  log "Zero writes to super, Slot A (_a), or Slot B (_b)."
  exit 0
fi

for tool in unpack_bootimg mkbootimg lz4 cpio clang; do
  command -v "$tool" >/dev/null 2>&1 || die "${tool} not found in PATH"
done

for req in "${BASE_ABS}/boot.img" "${BASE_ABS}/init_boot.img" "${BASE_ABS}/vendor_boot.img"; do
  [[ -f "$req" ]] || die "Missing base image: ${req}"
done

mkdir -p "$OUT_ABS"
rm -rf "$WORK_RB"
mkdir -p "$WORK_RB"/{boot,init_boot,vendor_boot,merged_rd}

# 1. Compile static arm64 drm_log & ramboot_init
log "Compiling static AArch64 logger/drm_log and /init wrapper..."
clang --target=aarch64-linux-gnu -nostdlib -static -fuse-ld=lld -O2 -fno-stack-protector -fno-builtin \
  "${REPO_ROOT}/logger/drm_log.c" -o "${REPO_ROOT}/logger/drm_log"
clang --target=aarch64-linux-gnu -nostdlib -static -fuse-ld=lld -O2 -fno-stack-protector \
  "${REPO_ROOT}/logger/ramboot_init.c" -o "${WORK_RB}/ramboot_init"

# 2. Unpack boot.img, init_boot.img, vendor_boot.img
unpack_bootimg --boot_img "${BASE_ABS}/boot.img" --out "${WORK_RB}/boot" >/dev/null
unpack_bootimg --boot_img "${BASE_ABS}/init_boot.img" --out "${WORK_RB}/init_boot" >/dev/null
unpack_bootimg --boot_img "${BASE_ABS}/vendor_boot.img" --out "${WORK_RB}/vendor_boot" >/dev/null

# 3. Merge vendor_ramdisk00 + init_boot ramdisk
log "Merging vendor_ramdisk00 + init_boot ramdisk..."
lz4 -d -c "${WORK_RB}/vendor_boot/vendor_ramdisk00" | (cd "${WORK_RB}/merged_rd" && cpio -idmu 2>/dev/null)
lz4 -d -c "${WORK_RB}/init_boot/ramdisk" | (cd "${WORK_RB}/merged_rd" && cpio -idmu 2>/dev/null)

# 4. Strip AVB checks from first_stage_ramdisk/fstab.qcom
FSTAB="${WORK_RB}/merged_rd/first_stage_ramdisk/fstab.qcom"
if [[ -f "$FSTAB" ]]; then
  sed -i -E 's/,avb=[^,[:space:]]+//g; s/,avb_keys=[^,[:space:]]+//g' "$FSTAB"
  log "Stripped avb/avb_keys from first_stage_ramdisk/fstab.qcom"
fi

# 5. Add debug + HWC/VNDK props + /drm_log + /init -> /init.real
cat > "${WORK_RB}/merged_rd/prop.default" <<'EOF'
ro.debuggable=1
ro.adb.secure=0
ro.secure=0
persist.sys.usb.config=adb
ro.boot.selinux=permissive
ro.vndk.version=33
ro.product.first_api_level=33
EOF
chmod 0644 "${WORK_RB}/merged_rd/prop.default"
cp -f "${WORK_RB}/merged_rd/prop.default" "${WORK_RB}/merged_rd/adb_debug.prop"

[[ -e "${WORK_RB}/merged_rd/init" ]] || die "Expected /init in merged ramdisk"
mv -f "${WORK_RB}/merged_rd/init" "${WORK_RB}/merged_rd/init.real"
cp -f "${REPO_ROOT}/logger/drm_log" "${WORK_RB}/merged_rd/drm_log"
cp -f "${WORK_RB}/ramboot_init" "${WORK_RB}/merged_rd/init"
chmod 0755 "${WORK_RB}/merged_rd/init" "${WORK_RB}/merged_rd/init.real" "${WORK_RB}/merged_rd/drm_log"

# 6. Repack merged ramdisk (cpio newc + lz4 -l -9)
log "Packing merged ramdisk..."
(cd "${WORK_RB}/merged_rd" && find . | LC_ALL=C sort | cpio -o -H newc --quiet | lz4 -l -9 -c > "${WORK_RB}/merged_ramdisk.lz4")

# 7. Build fastboot-bootable header v2 image
BOOTCONFIG_INLINE="$(tr '\n' ' ' < "${WORK_RB}/vendor_boot/bootconfig" 2>/dev/null || true)"
CMDLINE="androidboot.selinux=permissive ${BOOTCONFIG_INLINE} video=vfb:640x400,bpp=32,memsize=3072000 disable_dma32=on"

log "Building ${OUT_IMG} (header_version 2 for fastboot boot)..."
mkbootimg \
  --header_version 2 \
  --kernel "${WORK_RB}/boot/kernel" \
  --ramdisk "${WORK_RB}/merged_ramdisk.lz4" \
  --dtb "${WORK_RB}/vendor_boot/dtb" \
  --pagesize 4096 \
  --base 0x00000000 \
  --kernel_offset 0x00008000 \
  --ramdisk_offset 0x01000000 \
  --tags_offset 0x00000100 \
  --dtb_offset 0x01f00000 \
  --cmdline "$CMDLINE" \
  -o "$OUT_IMG"

rm -rf "$WORK_RB"
log "OK: ${OUT_IMG} ($(stat -c%s "$OUT_IMG") bytes)"
