#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=../config/nuwa.env
source "${REPO_ROOT}/config/nuwa.env"

DRY_RUN=false
DO_REBOOT=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --reboot) DO_REBOOT=true; shift ;;
    *) printf '[04_flash_slot_a] ERROR: Unknown argument: %s\n' "$1" >&2; exit 1 ;;
  esac
done

log() { printf '[04_flash_slot_a] %s\n' "$*"; }
die() { printf '[04_flash_slot_a] ERROR: %s\n' "$*" >&2; exit 1; }

BACKUP_MARKER="${REPO_ROOT}/${WORK_DIR}/backup_slot_b/.verified"
BASE_ABS="${REPO_ROOT}/${NUWA_BASE_DIR}"
OUT_ABS="${REPO_ROOT}/${OUT_DIR}"

# Hard safety assertions on config
[[ "$TARGET_SLOT" == "a" ]] || die "TARGET_SLOT must be 'a', got '${TARGET_SLOT}'"
[[ "$PROTECTED_SLOT" == "b" ]] || die "PROTECTED_SLOT must be 'b', got '${PROTECTED_SLOT}'"

# Mandatory Slot B backup gate (skip only in --dry-run)
if ! $DRY_RUN && [[ ! -f "$BACKUP_MARKER" ]]; then
  die "HARD SAFETY ABORT: Missing verified Slot B backup marker: ${BACKUP_MARKER}. Run ./scripts/08_backup_slot_b.sh --reboot-to-recovery first!"
fi

# Physical Slot A boot/AVB partitions (HyperOS 3.0 base; AVB disabled on *_a ONLY)
BOOT_PARTS=(boot init_boot vendor_boot dtbo)
AVB_PARTS=(vbmeta vbmeta_system)

# Dynamic Slot A partitions inside super
DYNAMIC_BASE=(vendor odm vendor_dlkm)
DYNAMIC_PORT=(system system_ext product)

BOOT_CMDS=()
for part in "${BOOT_PARTS[@]}"; do
  BOOT_CMDS+=("fastboot flash ${part}_a ${BASE_ABS}/${part}.img")
done
for part in "${AVB_PARTS[@]}"; do
  BOOT_CMDS+=("fastboot --disable-verity --disable-verification flash ${part}_a ${BASE_ABS}/${part}.img")
done

# Helper: compute exact raw byte size of an image (handles sparse or raw)
raw_image_bytes() {
  local img="$1"
  local magic
  magic="$(od -An -tx1 -N4 "$img" 2>/dev/null | tr -d ' \n')"
  if [[ "$magic" == "3aff26ed" ]]; then
    # Sparse header: blk_sz (u32 LE @ offset 12), total_blks (u32 LE @ offset 16)
    python3 - "$img" <<'PY'
import struct, sys
with open(sys.argv[1], "rb") as f:
    f.seek(12)
    blk_sz, total_blks = struct.unpack("<II", f.read(8))
print(blk_sz * total_blks)
PY
  else
    stat -c%s "$img"
  fi
}

# Validate no flash/erase command ever targets *_b or forbidden partitions
assert_no_forbidden_flash() {
  local cmd="$1"
  if [[ "$cmd" =~ (flash|erase)[[:space:]]+[a-zA-Z0-9_]+_b([[:space:]]|$) ]]; then
    die "HARD SAFETY ABORT: Refusing flash/erase targeting slot '_b': ${cmd}"
  fi
  if [[ "$cmd" =~ --set-active=b([[:space:]]|$) ]]; then
    die "HARD SAFETY ABORT: Refusing command switching to slot 'b': ${cmd}"
  fi
  for forbidden in "${FORBIDDEN_PARTITIONS[@]}"; do
    if [[ "$cmd" =~ [[:space:]]${forbidden}(_[ab])?([[:space:]]|$) ]]; then
      die "HARD SAFETY ABORT: Refusing command touching forbidden partition '${forbidden}': ${cmd}"
    fi
  done
}

for cmd in "${BOOT_CMDS[@]}"; do
  assert_no_forbidden_flash "$cmd"
done

log "=== SLOT A SINGLE-SLOT SUPER PLAN (AVB disabled on *_a ONLY) ==="
log "Physical *_b partitions (boot/init_boot/vendor_boot/dtbo/vbmeta/vbmeta_system): UNTOUCHED"
log "Forbidden partitions (userdata/persist/modem/efs): UNTOUCHED"
log "Verified backup marker: $([[ -f "$BACKUP_MARKER" ]] && echo 'PRESENT' || echo 'MISSING (required before live flash)')"
log ""
log "Phase 1 (bootloader/fastbootd) — physical *_a partitions:"
for cmd in "${BOOT_CMDS[@]}"; do
  log "  ${cmd}"
done
log ""
log "Phase 2 (fastbootd) — single-slot super layout (Slot A dynamic partitions):"
TOTAL_NEEDED=0
for part in "${DYNAMIC_BASE[@]}"; do
  img="${BASE_ABS}/${part}.img"
  if [[ -f "$img" ]]; then
    sz="$(raw_image_bytes "$img")"
    TOTAL_NEEDED=$((TOTAL_NEEDED + sz))
    log "  create-logical-partition ${part}_a ${sz}  -> flash ${part}_a ${img}"
  else
    log "  [MISSING] ${img}"
  fi
done
for part in "${DYNAMIC_PORT[@]}"; do
  img="${OUT_ABS}/${part}.img"
  if [[ -f "$img" ]]; then
    sz="$(raw_image_bytes "$img")"
    TOTAL_NEEDED=$((TOTAL_NEEDED + sz))
    log "  create-logical-partition ${part}_a ${sz}  -> flash ${part}_a ${img}"
  else
    log "  [MISSING] ${img}"
  fi
done
log "  Total Slot A dynamic bytes: ${TOTAL_NEEDED} ($((TOTAL_NEEDED / 1024 / 1024)) MiB) / 9216 MiB super"
log "  fastboot --set-active=a"
$DO_REBOOT && log "  fastboot reboot" || log "  (reboot paused — pass --reboot or run 'fastboot reboot' manually)"

if $DRY_RUN; then
  log "DRY-RUN complete. No device partitions modified."
  exit 0
fi

command -v fastboot >/dev/null 2>&1 || die "fastboot not found in PATH"

# Ensure all required images exist
for part in "${BOOT_PARTS[@]}" "${AVB_PARTS[@]}" "${DYNAMIC_BASE[@]}"; do
  [[ -f "${BASE_ABS}/${part}.img" ]] || die "Missing base image: ${BASE_ABS}/${part}.img"
done
for part in "${DYNAMIC_PORT[@]}"; do
  [[ -f "${OUT_ABS}/${part}.img" ]] || die "Missing patched image: ${OUT_ABS}/${part}.img"
done

cat <<'EOF'

========================================================================
SINGLE-SLOT SUPER FLASH CONFIRMATION (SLOT A ONLY)
- Requires verified Slot B backup at: work/backup_slot_b/.verified
- Physical *_b (boot, init_boot, vendor_boot, dtbo, vbmeta, vbmeta_system): UNTOUCHED
- Forbidden (userdata, persist, modem, efs): UNTOUCHED
- Note: Old logical entries in super are recreated as Slot A *_a ONLY
        to fit Pixel 11 + HyperOS 3.0 inside the 9,216 MiB super partition.
- Rollback: ./scripts/05_rollback_b.sh --restore
========================================================================
EOF

read -r -p "Type 'YES-SINGLE-SLOT-A' to proceed: " CONFIRM
[[ "$CONFIRM" == "YES-SINGLE-SLOT-A" ]] || die "Aborted by user."

# Check we are in fastbootd (userspace) for logical partition commands
IS_US="$(fastboot getvar is-userspace 2>&1 | awk -F': *' '/is-userspace:/ {print $2; exit}' | tr -d '\r')"
if [[ "$IS_US" != "yes" ]]; then
  log "Rebooting to fastbootd (userspace fastboot)..."
  fastboot reboot fastboot
fi

# Phase 1: Flash physical *_a boot + AVB-disabled vbmeta*_a
for cmd in "${BOOT_CMDS[@]}"; do
  assert_no_forbidden_flash "$cmd"
  log "EXEC: ${cmd}"
  # shellcheck disable=SC2086
  $cmd
done

# Phase 2: Clear old logical partition entries in super metadata (requires verified Slot B backup above)
for lp in system system_ext product system_dlkm vendor odm vendor_dlkm; do
  for s in a b; do
    fastboot delete-logical-partition "${lp}_${s}" 2>/dev/null || true
    fastboot delete-logical-partition "${lp}_${s}-cow" 2>/dev/null || true
  done
done

# Create & flash Slot A dynamic partitions sized to exact raw bytes
for part in "${DYNAMIC_BASE[@]}"; do
  img="${BASE_ABS}/${part}.img"
  sz="$(raw_image_bytes "$img")"
  cmd="fastboot flash ${part}_a ${img}"
  assert_no_forbidden_flash "$cmd"
  log "Creating ${part}_a (${sz} bytes) and flashing..."
  fastboot create-logical-partition "${part}_a" "$sz"
  $cmd
done

for part in "${DYNAMIC_PORT[@]}"; do
  img="${OUT_ABS}/${part}.img"
  sz="$(raw_image_bytes "$img")"
  cmd="fastboot flash ${part}_a ${img}"
  assert_no_forbidden_flash "$cmd"
  log "Creating ${part}_a (${sz} bytes) and flashing..."
  fastboot create-logical-partition "${part}_a" "$sz"
  $cmd
done

fastboot --set-active=a
log "Active slot set to 'a'. Physical *_b boot/vbmeta and userdata remain untouched."

if $DO_REBOOT; then
  log "Rebooting into Slot A..."
  fastboot reboot
else
  log "Paused before reboot as requested. Run 'fastboot reboot' when ready (and keep 'adb logcat -b all > logs/bootlog.txt' running)."
fi
