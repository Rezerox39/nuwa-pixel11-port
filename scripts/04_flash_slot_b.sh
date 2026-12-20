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
    *) printf '[04_flash_slot_b] ERROR: Unknown argument: %s\n' "$1" >&2; exit 1 ;;
  esac
done

log() { printf '[04_flash_slot_b] %s\n' "$*"; }
die() { printf '[04_flash_slot_b] ERROR: %s\n' "$*" >&2; exit 1; }

BACKUP_MARKER="${REPO_ROOT}/${WORK_DIR}/backup_hyperos_a/.verified"
BASE_ABS="${REPO_ROOT}/${WORK_DIR}/nuwa_a17_base"
OUT_ABS="${REPO_ROOT}/${OUT_DIR}"

[[ "$PROTECTED_SLOT" == "a" ]] || die "PROTECTED_SLOT must be 'a', got '${PROTECTED_SLOT}'"

if ! $DRY_RUN && [[ ! -f "$BACKUP_MARKER" ]]; then
  die "HARD SAFETY ABORT: Missing verified HyperOS Slot A backup marker: ${BACKUP_MARKER}"
fi

FLASH_CMDS=(
  "fastboot flash boot_b ${BASE_ABS}/boot.img"
  "fastboot flash init_boot_b ${OUT_ABS}/init_boot_debug.img"
  "fastboot flash vendor_boot_b ${OUT_ABS}/vendor_boot_debug.img"
  "fastboot flash dtbo_b ${BASE_ABS}/dtbo.img"
  "fastboot --disable-verity --disable-verification flash vbmeta_b ${BASE_ABS}/vbmeta.img"
  "fastboot --disable-verity --disable-verification flash vbmeta_system_b ${BASE_ABS}/vbmeta_system.img"
  "fastboot flash super ${OUT_ABS}/super_slot_b.img"
)

assert_no_forbidden_flash() {
  local cmd="$1"
  if [[ "$cmd" =~ (flash|erase)[[:space:]]+[a-zA-Z0-9_]+_a([[:space:]]|$) ]]; then
    die "HARD SAFETY ABORT: Refusing flash/erase targeting protected slot '_a': ${cmd}"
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

log "=== SLOT B BOOTLOADER-FLASH PLAN (MATCHING A17 BASE + PIXEL 11) ==="
log "Physical *_a (boot_a/init_boot_a/vendor_boot_a/dtbo_a/vbmeta_a/vbmeta_system_a): UNTOUCHED"
log "Forbidden (userdata/persist/modem/efs): UNTOUCHED"
log "Verified HyperOS Slot A backup marker: $([[ -f "$BACKUP_MARKER" ]] && echo 'PRESENT' || echo 'MISSING')"
for cmd in "${FLASH_CMDS[@]}"; do
  log "  ${cmd}"
done
log "  fastboot --set-active=b"
$DO_REBOOT && log "  fastboot reboot" || log "  (paused before reboot — pass --reboot or run 'fastboot reboot')"

if $DRY_RUN; then
  log "DRY-RUN complete. 1-command restore: ./scripts/05_rollback_a.sh --restore"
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
  "${OUT_ABS}/super_slot_b.img"; do
  [[ -f "$req" ]] || die "Missing required image: ${req} (run ./scripts/09_build_debug_boot.sh first)"
done

cat <<'EOF'

========================================================================
SLOT B FLASH CONFIRMATION (BOOTLOADER FASTBOOT)
- Base: Matching Android 17 CP2A.260605.016 (OS3.0.309.0)
- Debug boot: init_boot_debug.img (kmsg->/metadata/slot_b_kmsg.txt) + vendor_boot_debug.img
- Super: out/super_slot_b.img (lpmake single-slot Slot B)
- Physical *_a & userdata/persist/modem/efs: UNTOUCHED
- 1-COMMAND RESTORE TO HYPEROS SLOT A:
    ./scripts/05_rollback_a.sh --restore
========================================================================
EOF

read -r -p "Type 'YES-SINGLE-SLOT-B' to proceed: " CONFIRM
[[ "$CONFIRM" == "YES-SINGLE-SLOT-B" ]] || die "Aborted by user."

for cmd in "${FLASH_CMDS[@]}"; do
  assert_no_forbidden_flash "$cmd"
  log "EXEC: ${cmd}"
  # shellcheck disable=SC2086
  $cmd
done

fastboot --set-active=b
log "Active slot set to 'b'."
log "Restore command if needed: ./scripts/05_rollback_a.sh --restore"

if $DO_REBOOT; then
  log "Rebooting into Slot B..."
  fastboot reboot
else
  log "Paused before reboot. Run 'fastboot reboot' when ready, or './scripts/05_rollback_a.sh --restore' to revert."
fi
