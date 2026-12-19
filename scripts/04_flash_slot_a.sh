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

[[ "$TARGET_SLOT" == "a" ]] || die "TARGET_SLOT must be 'a', got '${TARGET_SLOT}'"
[[ "$PROTECTED_SLOT" == "b" ]] || die "PROTECTED_SLOT must be 'b', got '${PROTECTED_SLOT}'"

if ! $DRY_RUN && [[ ! -f "$BACKUP_MARKER" ]]; then
  die "HARD SAFETY ABORT: Missing verified Slot B backup marker: ${BACKUP_MARKER}"
fi

# Bootloader-flashable commands (NO fastbootd / NO create-logical-partition needed)
FLASH_CMDS=(
  "fastboot flash boot_a ${BASE_ABS}/boot.img"
  "fastboot flash init_boot_a ${OUT_ABS}/init_boot_debug.img"
  "fastboot flash vendor_boot_a ${OUT_ABS}/vendor_boot_debug.img"
  "fastboot flash dtbo_a ${BASE_ABS}/dtbo.img"
  "fastboot --disable-verity --disable-verification flash vbmeta_a ${BASE_ABS}/vbmeta.img"
  "fastboot --disable-verity --disable-verification flash vbmeta_system_a ${BASE_ABS}/vbmeta_system.img"
  "fastboot flash super ${OUT_ABS}/super_slot_a.img"
)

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

for cmd in "${FLASH_CMDS[@]}"; do
  assert_no_forbidden_flash "$cmd"
done

log "=== SLOT A BOOTLOADER-FLASH PLAN (DEBUG BOOT + LPMAKE SUPER) ==="
log "Physical *_b (boot/init_boot/vendor_boot/dtbo/vbmeta/vbmeta_system): UNTOUCHED"
log "Forbidden (userdata/persist/modem/efs): UNTOUCHED"
log "Verified backup marker: $([[ -f "$BACKUP_MARKER" ]] && echo 'PRESENT' || echo 'MISSING')"
for cmd in "${FLASH_CMDS[@]}"; do
  log "  ${cmd}"
done
log "  fastboot --set-active=a"
$DO_REBOOT && log "  fastboot reboot" || log "  (paused before reboot — pass --reboot or run 'fastboot reboot')"

if $DRY_RUN; then
  log "DRY-RUN complete. Restore command: ./scripts/05_rollback_b.sh --restore"
  exit 0
fi

command -v fastboot >/dev/null 2>&1 || die "fastboot not found in PATH"

for req in \
  "${BASE_ABS}/boot.img" \
  "${BASE_ABS}/dtbo.img" \
  "${BASE_ABS}/vbmeta.img" \
  "${BASE_ABS}/vbmeta_system.img" \
  "${OUT_ABS}/init_boot_debug.img" \
  "${OUT_ABS}/vendor_boot_debug.img" \
  "${OUT_ABS}/super_slot_a.img"; do
  [[ -f "$req" ]] || die "Missing required image: ${req} (run ./scripts/09_build_debug_boot.sh first)"
done

cat <<'EOF'

========================================================================
SLOT A FLASH CONFIRMATION (BOOTLOADER FASTBOOT)
- Debug boot: init_boot_debug.img (early ADB) + vendor_boot_debug.img (SELinux permissive)
- Super: out/super_slot_a.img (lpmake single-slot Slot A)
- Physical *_b & userdata/persist/modem/efs: UNTOUCHED
- 1-COMMAND RESTORE TO PIXELOS SLOT B:
    ./scripts/05_rollback_b.sh --restore
========================================================================
EOF

read -r -p "Type 'YES-SINGLE-SLOT-A' to proceed: " CONFIRM
[[ "$CONFIRM" == "YES-SINGLE-SLOT-A" ]] || die "Aborted by user."

for cmd in "${FLASH_CMDS[@]}"; do
  assert_no_forbidden_flash "$cmd"
  log "EXEC: ${cmd}"
  # shellcheck disable=SC2086
  $cmd
done

fastboot --set-active=a
log "Active slot set to 'a'."
log "Restore command if needed: ./scripts/05_rollback_b.sh --restore"

if $DO_REBOOT; then
  log "Rebooting into Slot A (run 'adb logcat -b all > logs/bootlog.txt' to capture logs)..."
  fastboot reboot
else
  log "Paused before reboot. Run 'fastboot reboot' when ready, or './scripts/05_rollback_b.sh --restore' to revert."
fi
