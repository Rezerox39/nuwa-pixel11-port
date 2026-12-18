#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BACKUP_DIR="${REPO_ROOT}/work/backup_slot_b"

DRY_RUN=false
RESTORE_BACKUP=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --restore) RESTORE_BACKUP=true; shift ;;
    *) printf '[05_rollback_b] ERROR: Unknown argument: %s\n' "$1" >&2; exit 1 ;;
  esac
done

log() { printf '[05_rollback_b] %s\n' "$*"; }
die() { printf '[05_rollback_b] ERROR: %s\n' "$*" >&2; exit 1; }

DYNAMIC_PARTS=(system_b system_ext_b product_b vendor_b odm_b vendor_dlkm_b system_dlkm_b)
RAW_PARTS=(vbmeta_b vbmeta_system_b)

if $DRY_RUN; then
  if $RESTORE_BACKUP; then
    log "DRY-RUN: Would verify ${BACKUP_DIR}/SHA256SUMS, recreate Slot B logical partitions inside super in fastbootd, flash Slot B backup images + vbmeta_b + vbmeta_system_b, then run: fastboot --set-active=b && fastboot reboot"
  else
    log "DRY-RUN: Would execute: fastboot --set-active=b && fastboot reboot"
  fi
  exit 0
fi

command -v fastboot >/dev/null 2>&1 || die "fastboot not found in PATH"

if $RESTORE_BACKUP; then
  [[ -f "${BACKUP_DIR}/SHA256SUMS" ]] || die "Missing backup checksums: ${BACKUP_DIR}/SHA256SUMS"
  log "Verifying Slot B backup integrity..."
  (cd "$BACKUP_DIR" && sha256sum -c SHA256SUMS)

  IS_US="$(fastboot getvar is-userspace 2>&1 | awk -F': *' '/is-userspace:/ {print $2; exit}' | tr -d '\r')"
  if [[ "$IS_US" != "yes" ]]; then
    log "Rebooting into fastbootd to restore Slot B dynamic partitions..."
    fastboot reboot fastboot
  fi

  # Clear Slot A logical partitions to make room for Slot B
  for lp in system system_ext product system_dlkm vendor odm vendor_dlkm; do
    fastboot delete-logical-partition "${lp}_a" 2>/dev/null || true
    fastboot delete-logical-partition "${lp}_b" 2>/dev/null || true
  done

  for part in "${DYNAMIC_PARTS[@]}"; do
    img="${BACKUP_DIR}/${part}.img"
    [[ -f "$img" ]] || die "Missing backup image: ${img}"
    sz="$(stat -c%s "$img")"
    log "Restoring ${part} (${sz} bytes)..."
    fastboot create-logical-partition "$part" "$sz"
    fastboot flash "$part" "$img"
  done

  for part in "${RAW_PARTS[@]}"; do
    img="${BACKUP_DIR}/${part}.img"
    [[ -f "$img" ]] || die "Missing backup image: ${img}"
    log "Restoring ${part}..."
    fastboot flash "$part" "$img"
  done
fi

log "Switching active slot back to protected Slot B (PixelOS lifeline) and rebooting..."
fastboot --set-active=b && fastboot reboot
