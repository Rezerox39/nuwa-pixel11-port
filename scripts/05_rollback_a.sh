#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BACKUP_DIR="${REPO_ROOT}/work/backup_hyperos_a"

DRY_RUN=false
RESTORE_BACKUP=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --restore) RESTORE_BACKUP=true; shift ;;
    *) printf '[05_rollback_a] ERROR: Unknown argument: %s\n' "$1" >&2; exit 1 ;;
  esac
done

log() { printf '[05_rollback_a] %s\n' "$*"; }
die() { printf '[05_rollback_a] ERROR: %s\n' "$*" >&2; exit 1; }

if $DRY_RUN; then
  if $RESTORE_BACKUP; then
    log "DRY-RUN: Would verify ${BACKUP_DIR}/SHA256SUMS, flash super.img + vbmeta_a + vbmeta_system_a directly from bootloader fastboot, then run: fastboot --set-active=a && fastboot reboot"
  else
    log "DRY-RUN: Would execute: fastboot --set-active=a && fastboot reboot"
  fi
  exit 0
fi

command -v fastboot >/dev/null 2>&1 || die "fastboot not found in PATH"

if $RESTORE_BACKUP; then
  [[ -f "${BACKUP_DIR}/.verified" ]] || die "Missing verified backup marker: ${BACKUP_DIR}/.verified"
  [[ -f "${BACKUP_DIR}/SHA256SUMS" ]] || die "Missing backup checksums: ${BACKUP_DIR}/SHA256SUMS"
  log "Verifying HyperOS Slot A backup checksums..."
  (cd "$BACKUP_DIR" && sha256sum -c SHA256SUMS)

  log "Flashing full HyperOS Slot A super.img directly from bootloader fastboot..."
  fastboot flash super "${BACKUP_DIR}/super.img"
  fastboot flash vbmeta_a "${BACKUP_DIR}/vbmeta_a.img"
  fastboot flash vbmeta_system_a "${BACKUP_DIR}/vbmeta_system_a.img"
fi

log "Switching active slot back to protected Slot A (HyperOS lifeline) and rebooting..."
fastboot --set-active=a && fastboot reboot
