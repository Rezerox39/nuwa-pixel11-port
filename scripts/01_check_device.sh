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

log() { printf '[01_check_device] %s\n' "$*"; }
die() { printf '[01_check_device] ERROR: %s\n' "$*" >&2; exit 1; }

# Safety guard: refuse any action that tries to modify *_b
assert_safe_cmd() {
  local cmd="$*"
  if [[ "$cmd" =~ (flash|erase|resize-logical-partition|create-logical-partition|delete-logical-partition)[[:space:]]+[^[:space:]]*_b([[:space:]]|$) ]]; then
    die "SAFETY ABORT: Command targets protected slot B (_b): ${cmd}"
  fi
}

mkdir -p "${REPO_ROOT}/${LOGS_DIR}"
OUT_REPORT="${REPO_ROOT}/${LOGS_DIR}/super_sizes.txt"

if $DRY_RUN; then
  log "DRY-RUN: Would inspect connected device via adb/fastboot."
  log "DRY-RUN: Protected slot = _${PROTECTED_SLOT}, Target slot = _${TARGET_SLOT}."
  log "DRY-RUN: Would verify current-slot is '${PROTECTED_SLOT}'."
  log "DRY-RUN: Would dump partition-size for 'super' and dynamic partitions into ${OUT_REPORT}."
  log "DRY-RUN: Slot-B safety guard active."
  exit 0
fi

command -v adb >/dev/null 2>&1 || die "adb not found in PATH"
command -v fastboot >/dev/null 2>&1 || die "fastboot not found in PATH"

# Check fastboot first (bootloader or fastbootd), then adb
FB_DEV="$(fastboot devices | awk 'NF>=2 {print $1; exit}')"
ADB_DEV="$(adb devices | awk 'NR>1 && $2=="device" {print $1; exit}')"

if [[ -n "$FB_DEV" ]]; then
  log "Detected device in fastboot mode: ${FB_DEV}"

  CURRENT_SLOT="$(fastboot getvar current-slot 2>&1 | awk -F': *' '/current-slot:/ {print $2; exit}' | tr -d '\r')"
  log "Current active slot: '${CURRENT_SLOT:-unknown}'"

  if [[ "$CURRENT_SLOT" != "$PROTECTED_SLOT" ]]; then
    die "Expected active slot '${PROTECTED_SLOT}', got '${CURRENT_SLOT:-unknown}'. Aborting for safety."
  fi
  log "OK: Protected slot '_${PROTECTED_SLOT}' is active."

  {
    echo "# nuwa fastboot partition size dump ($(date -Iseconds))"
    echo "current-slot=${CURRENT_SLOT}"
    echo "is-userspace=$(fastboot getvar is-userspace 2>&1 | awk -F': *' '/is-userspace:/ {print $2; exit}' | tr -d '\r')"
    echo "super-size=$(fastboot getvar partition-size:super 2>&1 | awk -F': *' '/partition-size:super:/ {print $2; exit}' | tr -d '\r')"
    for part in "${PORT_PARTITIONS[@]}" "${BASE_PARTITIONS[@]}"; do
      for s in a b; do
        sz="$(fastboot getvar "partition-size:${part}_${s}" 2>&1 | awk -F': *' "/partition-size:${part}_${s}:/ {print \$2; exit}" | tr -d '\r')"
        [[ -n "$sz" ]] && echo "partition-size:${part}_${s}=${sz}"
      done
    done
  } | tee "$OUT_REPORT"

  log "Saved partition size report to ${OUT_REPORT}"
elif [[ -n "$ADB_DEV" ]]; then
  log "Detected device in adb mode: ${ADB_DEV}"

  SLOT_SUFFIX="$(adb shell getprop ro.boot.slot_suffix | tr -d '\r')"
  log "Current ro.boot.slot_suffix: '${SLOT_SUFFIX:-unknown}'"

  if [[ "$SLOT_SUFFIX" != "_${PROTECTED_SLOT}" ]]; then
    die "Expected slot suffix '_${PROTECTED_SLOT}', got '${SLOT_SUFFIX:-unknown}'. Aborting for safety."
  fi
  log "OK: Protected slot '_${PROTECTED_SLOT}' is active."

  {
    echo "# nuwa adb device info dump ($(date -Iseconds))"
    echo "slot_suffix=${SLOT_SUFFIX}"
    echo "device=$(adb shell getprop ro.product.device | tr -d '\r')"
    echo "android_release=$(adb shell getprop ro.build.version.release | tr -d '\r')"
    echo "vndk_version=$(adb shell getprop ro.vndk.version | tr -d '\r')"
    echo "first_api_level=$(adb shell getprop ro.product.first_api_level | tr -d '\r')"
  } | tee "$OUT_REPORT"

  log "Device is booted in Android (adb). Reboot to fastbootd later to dump dynamic 'super' sizes:"
  log "  adb reboot fastboot && ./scripts/01_check_device.sh"
else
  die "No device detected in adb or fastboot mode. Connect Xiaomi 13 Pro (nuwa) with USB debugging or fastboot."
fi
