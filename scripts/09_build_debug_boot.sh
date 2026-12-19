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

log() { printf '[09_build_debug_boot] %s\n' "$*"; }
die() { printf '[09_build_debug_boot] ERROR: %s\n' "$*" >&2; exit 1; }

BASE_ABS="${REPO_ROOT}/${NUWA_BASE_DIR}"
OUT_ABS="${REPO_ROOT}/${OUT_DIR}"
WORK_BOOT="${REPO_ROOT}/${WORK_DIR}/debug_boot_build"
WORK_SUPER="${REPO_ROOT}/${WORK_DIR}/super_raw"

SUPER_SIZE=9663676416
GROUP_MAX=9659482112

if $DRY_RUN; then
  log "=== DRY-RUN MODE ==="
  log "1) Would patch ${BASE_ABS}/vendor_boot.img -> ${OUT_ABS}/vendor_boot_debug.img (bootconfig: androidboot.selinux=permissive)"
  log "2) Would patch ${BASE_ABS}/init_boot.img   -> ${OUT_ABS}/init_boot_debug.img (pre-init kmsg->/cache/slot_a_kmsg.txt logger + prop.default)"
  log "3) Would build sparse ${OUT_ABS}/super_slot_a.img via lpmake (super=${SUPER_SIZE} bytes, group=qti_dynamic_partitions_a, incl system_dlkm_a)"
  exit 0
fi

for tool in unpack_bootimg mkbootimg lz4 cpio simg2img lpmake clang; do
  command -v "$tool" >/dev/null 2>&1 || die "${tool} not found in PATH"
done

mkdir -p "$OUT_ABS" "$WORK_BOOT" "$WORK_SUPER"

# ---------------------------------------------------------------------------
# 1. Patch vendor_boot.img -> out/vendor_boot_debug.img (SELinux permissive)
# ---------------------------------------------------------------------------
log "Unpacking ${BASE_ABS}/vendor_boot.img..."
VB_DIR="${WORK_BOOT}/vendor_boot"
rm -rf "$VB_DIR" && mkdir -p "$VB_DIR"
MKARGS_VB="$(unpack_bootimg --boot_img "${BASE_ABS}/vendor_boot.img" --out "$VB_DIR" --format=mkbootimg)"

BC_FILE="${VB_DIR}/bootconfig"
[[ -f "$BC_FILE" ]] || die "bootconfig not found in unpacked vendor_boot"
if ! grep -q "androidboot.selinux=permissive" "$BC_FILE"; then
  printf '\nandroidboot.selinux=permissive\n' >> "$BC_FILE"
fi
log "Updated vendor_boot bootconfig:"
sed 's/^/  /' "$BC_FILE"

eval "mkbootimg ${MKARGS_VB} --vendor_boot \"${OUT_ABS}/vendor_boot_debug.img\""
log "OK: ${OUT_ABS}/vendor_boot_debug.img ($(stat -c%s "${OUT_ABS}/vendor_boot_debug.img") bytes)"

# ---------------------------------------------------------------------------
# 2. Patch init_boot.img -> out/init_boot_debug.img (early ADB + debuggable)
# ---------------------------------------------------------------------------
log "Unpacking ${BASE_ABS}/init_boot.img..."
IB_DIR="${WORK_BOOT}/init_boot"
IB_RD="${WORK_BOOT}/init_rd"
rm -rf "$IB_DIR" "$IB_RD" && mkdir -p "$IB_DIR" "$IB_RD"
MKARGS_IB="$(unpack_bootimg --boot_img "${BASE_ABS}/init_boot.img" --out "$IB_DIR" --format=mkbootimg)"

lz4 -d -c "${IB_DIR}/ramdisk" | (cd "$IB_RD" && cpio -idmu 2>/dev/null)

# Write /prop.default & /adb_debug.prop inside init_boot ramdisk
cat > "${IB_RD}/prop.default" <<'EOF'
ro.debuggable=1
ro.adb.secure=0
ro.secure=0
persist.sys.usb.config=adb
ro.boot.selinux=permissive
EOF
chmod 0644 "${IB_RD}/prop.default"
cp -f "${IB_RD}/prop.default" "${IB_RD}/adb_debug.prop"

# Install freestanding static arm64 pre-init /dev/kmsg -> /cache/slot_a_kmsg.txt wrapper
[[ -e "${IB_RD}/init" ]] || die "Expected /init inside init_boot ramdisk"
mv -f "${IB_RD}/init" "${IB_RD}/init.real"
clang --target=aarch64-linux-gnu -nostdlib -static -fuse-ld=lld -O2 -fno-stack-protector \
  "${SCRIPT_DIR}/init_kmsg_logger.c" -o "${IB_RD}/init"
chmod 0755 "${IB_RD}/init" "${IB_RD}/init.real"
log "Embedded static arm64 pre-init kmsg logger (/init -> /init.real)"

log "Repacking init_boot ramdisk (cpio newc + lz4 -l -9)..."
(cd "$IB_RD" && find . | LC_ALL=C sort | cpio -o -H newc --quiet | lz4 -l -9 -c > "${IB_DIR}/ramdisk")

eval "mkbootimg ${MKARGS_IB} -o \"${OUT_ABS}/init_boot_debug.img\""
log "OK: ${OUT_ABS}/init_boot_debug.img ($(stat -c%s "${OUT_ABS}/init_boot_debug.img") bytes)"

# ---------------------------------------------------------------------------
# 3. Build single-slot super_slot_a.img via lpmake (bootloader-flashable!)
# ---------------------------------------------------------------------------
rm -rf "$WORK_SUPER" && mkdir -p "$WORK_SUPER"

to_raw() {
  local src="$1" dst="$2"
  local magic
  magic="$(od -An -tx1 -N4 "$src" 2>/dev/null | tr -d ' \n')"
  if [[ "$magic" == "3aff26ed" ]]; then
    simg2img "$src" "$dst"
  else
    cp -f --reflink=auto "$src" "$dst"
  fi
}

log "Preparing raw partitions for lpmake..."
to_raw "${BASE_ABS}/vendor.img"      "${WORK_SUPER}/vendor_a.img"
to_raw "${BASE_ABS}/odm.img"         "${WORK_SUPER}/odm_a.img"
to_raw "${BASE_ABS}/vendor_dlkm.img" "${WORK_SUPER}/vendor_dlkm_a.img"
to_raw "${BASE_ABS}/system_dlkm.img" "${WORK_SUPER}/system_dlkm_a.img"
to_raw "${OUT_ABS}/system.img"       "${WORK_SUPER}/system_a.img"
to_raw "${OUT_ABS}/system_ext.img"   "${WORK_SUPER}/system_ext_a.img"
to_raw "${OUT_ABS}/product.img"      "${WORK_SUPER}/product_a.img"

LP_ARGS=(
  --metadata-size 65536
  --super-name super
  --metadata-slots 2
  --device "super:${SUPER_SIZE}"
  --group "qti_dynamic_partitions_a:${GROUP_MAX}"
  --sparse
  --output "${OUT_ABS}/super_slot_a.img"
)

TOTAL_RAW=0
for p in vendor_a odm_a vendor_dlkm_a system_dlkm_a system_a system_ext_a product_a; do
  img="${WORK_SUPER}/${p}.img"
  sz="$(stat -c%s "$img")"
  TOTAL_RAW=$((TOTAL_RAW + sz))
  LP_ARGS+=(
    --partition "${p}:readonly:${sz}:qti_dynamic_partitions_a"
    --image "${p}=${img}"
  )
done

log "Total raw Slot A partitions: ${TOTAL_RAW} bytes ($((TOTAL_RAW / 1024 / 1024)) MiB) / $((SUPER_SIZE / 1024 / 1024)) MiB super"
(( TOTAL_RAW < GROUP_MAX )) || die "Slot A partitions exceed group max size!"

log "Running lpmake -> ${OUT_ABS}/super_slot_a.img..."
lpmake "${LP_ARGS[@]}"

rm -rf "$WORK_BOOT" "$WORK_SUPER"
log "OK: ${OUT_ABS}/super_slot_a.img ($(stat -c%s "${OUT_ABS}/super_slot_a.img") bytes, sparse)"
