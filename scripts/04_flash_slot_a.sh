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

log() { printf '[04_flash_slot_a] %s\n' "$*"; }
die() { printf '[04_flash_slot_a] ERROR: %s\n' "$*" >&2; exit 1; }

# Hard safety assertions on config
[[ "$TARGET_SLOT" == "a" ]] || die "TARGET_SLOT must be 'a', got '${TARGET_SLOT}'"
[[ "$PROTECTED_SLOT" == "b" ]] || die "PROTECTED_SLOT must be 'b', got '${PROTECTED_SLOT}'"

# Build the exact ordered list of fastboot commands targeting *_a ONLY
FLASH_CMDS=()

for part in "${BASE_PARTITIONS[@]}"; do
  img="${REPO_ROOT}/${NUWA_BASE_DIR}/${part}.img"
  FLASH_CMDS+=("fastboot flash ${part}_a ${img}")
done

for part in "${PORT_PARTITIONS[@]}"; do
  img="${REPO_ROOT}/${OUT_DIR}/${part}.img"
  FLASH_CMDS+=("fastboot flash ${part}_a ${img}")
done

FLASH_CMDS+=("fastboot --set-active=a")
FLASH_CMDS+=("fastboot reboot")

# Hard-fail if ANY command targets a *_b partition or forbidden partition
for cmd in "${FLASH_CMDS[@]}"; do
  if [[ "$cmd" =~ (^|[[:space:]])[a-zA-Z0-9_]+_b([[:space:]]|$) ]]; then
    die "HARD SAFETY ABORT: Refusing command targeting slot '_b': ${cmd}"
  fi
  if [[ "$cmd" =~ --set-active=b([[:space:]]|$) ]]; then
    die "HARD SAFETY ABORT: Refusing command switching to slot 'b': ${cmd}"
  fi
  for forbidden in "${FORBIDDEN_PARTITIONS[@]}"; do
    if [[ "$cmd" =~ [[:space:]]${forbidden}(_[ab])?([[:space:]]|$) ]]; then
      die "HARD SAFETY ABORT: Refusing command touching forbidden partition '${forbidden}': ${cmd}"
    fi
  done
done

log "Verified command plan (0 references to *_b or forbidden partitions):"
for cmd in "${FLASH_CMDS[@]}"; do
  log "  ${cmd}"
done

if $DRY_RUN; then
  log "DRY-RUN: No images flashed. Slot B remains untouched."
  log "DRY-RUN: Rollback command ready: ./scripts/05_rollback_b.sh"
  exit 0
fi

command -v fastboot >/dev/null 2>&1 || die "fastboot not found in PATH"

# Ensure all required images exist before touching the device
for part in "${BASE_PARTITIONS[@]}"; do
  [[ -f "${REPO_ROOT}/${NUWA_BASE_DIR}/${part}.img" ]] || die "Missing base image: ${NUWA_BASE_DIR}/${part}.img"
done
for part in "${PORT_PARTITIONS[@]}"; do
  [[ -f "${REPO_ROOT}/${OUT_DIR}/${part}.img" ]] || die "Missing ported image: ${OUT_DIR}/${part}.img"
done

cat <<'EOF'

========================================================================
SAFETY CHECK BEFORE FLASHING SLOT A
- Protected lifeline (UNTOUCHED): Slot B (_b) PixelOS Android 16
- Target experimental slot      : Slot A (_a) ONLY
- Instant rollback if needed    : ./scripts/05_rollback_b.sh
                                  (fastboot --set-active=b && fastboot reboot)
========================================================================
EOF

read -r -p "Type 'YES-FLASH-SLOT-A' to proceed: " CONFIRM
[[ "$CONFIRM" == "YES-FLASH-SLOT-A" ]] || die "Aborted by user."

for cmd in "${FLASH_CMDS[@]}"; do
  log "EXEC: ${cmd}"
  # shellcheck disable=SC2086
  $cmd
done

log "Slot A flash complete. Rebooting into Slot A."
log "To capture logs: adb logcat -b all > logs/bootlog.txt"
log "If Slot A fails to boot, enter fastboot and run: ./scripts/05_rollback_b.sh"
