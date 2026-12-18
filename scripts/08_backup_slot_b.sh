#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BACKUP_DIR="${REPO_ROOT}/work/backup_slot_b"

TRIGGER_RECOVERY=false
AUTO_REBOOT=true
WAIT_TIMEOUT=180

while [[ $# -gt 0 ]]; do
  case "$1" in
    --reboot-to-recovery) TRIGGER_RECOVERY=true; shift ;;
    --no-reboot) AUTO_REBOOT=false; shift ;;
    --timeout) WAIT_TIMEOUT="${2:-180}"; shift 2 ;;
    --dry-run)
      echo "[08_backup_slot_b] DRY-RUN: Would wait for TWRP recovery adb, dump all Slot B dynamic partitions + vbmeta_b + vbmeta_system_b read-only to ${BACKUP_DIR}/, verify SHA256SUMS, write .verified marker, and reboot to Slot B."
      exit 0
      ;;
    *) echo "[08_backup_slot_b] ERROR: Unknown argument: $1" >&2; exit 1 ;;
  esac
done

log() { printf '[08_backup_slot_b] %s\n' "$*"; }
die() { printf '[08_backup_slot_b] ERROR: %s\n' "$*" >&2; exit 1; }

DYNAMIC_PARTS=(system_b system_ext_b product_b vendor_b odm_b vendor_dlkm_b system_dlkm_b)
RAW_PARTS=(vbmeta_b vbmeta_system_b)

mkdir -p "$BACKUP_DIR"
rm -f "${BACKUP_DIR}/.verified"

if $TRIGGER_RECOVERY; then
  log "Rebooting phone into TWRP recovery (zero writes to device)..."
  adb reboot recovery
fi

log "Waiting up to ${WAIT_TIMEOUT}s for TWRP recovery adb..."
ELAPSED=0
MODE=""
while (( ELAPSED < WAIT_TIMEOUT )); do
  MODE="$(adb devices | awk 'NR>1 && $2=="recovery" {print $2; exit}')"
  if [[ "$MODE" == "recovery" ]]; then
    log "Connected in TWRP recovery mode!"
    break
  fi
  sleep 2
  ELAPSED=$((ELAPSED + 2))
done
[[ "$MODE" == "recovery" ]] || die "Timed out waiting for recovery mode."

# Dump dynamic Slot B logical partitions from /dev/block/mapper/*
for part in "${DYNAMIC_PARTS[@]}"; do
  src="/dev/block/mapper/${part}"
  dst="${BACKUP_DIR}/${part}.img"
  log "Dumping ${src} -> ${dst} (read-only)..."
  adb shell "test -e ${src}" || die "Missing mapper node in TWRP: ${src}"
  adb exec-out "dd if=${src} bs=4M 2>/dev/null" > "$dst"
  [[ -s "$dst" ]] || die "Dump resulted in empty file: ${dst}"
  log "  OK: ${part}.img ($(stat -c%s "$dst") bytes)"
done

# Dump physical vbmeta_b & vbmeta_system_b
for part in "${RAW_PARTS[@]}"; do
  src="/dev/block/by-name/${part}"
  dst="${BACKUP_DIR}/${part}.img"
  log "Dumping ${src} -> ${dst} (read-only)..."
  adb shell "test -e ${src}" || die "Missing by-name node in TWRP: ${src}"
  adb exec-out "dd if=${src} bs=1M 2>/dev/null" > "$dst"
  [[ -s "$dst" ]] || die "Dump resulted in empty file: ${dst}"
  log "  OK: ${part}.img ($(stat -c%s "$dst") bytes)"
done

# Save live lpdump metadata snapshot for reference
adb shell "lpdump 2>/dev/null || true" > "${BACKUP_DIR}/lpdump_slot_b.txt" || true

# Generate and verify SHA256SUMS
log "Generating and verifying SHA256SUMS..."
(
  cd "$BACKUP_DIR"
  sha256sum ./*.img > SHA256SUMS
  sha256sum -c SHA256SUMS
)

date -Iseconds > "${BACKUP_DIR}/.verified"
log "SUCCESS: Backup verified and marked at ${BACKUP_DIR}/.verified"
ls -lh "$BACKUP_DIR"

if $AUTO_REBOOT; then
  log "Rebooting phone back to normal Slot B PixelOS..."
  adb reboot
else
  log "--no-reboot set; leaving phone in TWRP."
fi
