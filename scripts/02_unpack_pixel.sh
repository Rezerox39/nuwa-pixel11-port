#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=../config/nuwa.env
source "${REPO_ROOT}/config/nuwa.env"

DRY_RUN=false
SUPER_SIZE_BYTES=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --super-size) SUPER_SIZE_BYTES="${2:-}"; shift 2 ;;
    *) printf '[02_unpack_pixel] ERROR: Unknown argument: %s\n' "$1" >&2; exit 1 ;;
  esac
done

log() { printf '[02_unpack_pixel] %s\n' "$*"; }
die() { printf '[02_unpack_pixel] ERROR: %s\n' "$*" >&2; exit 1; }

OTA_PATH="${REPO_ROOT}/${PIXEL_OTA_ZIP}"
DEST_DIR="${REPO_ROOT}/${PIXEL_IMGS_DIR}"
SUPER_REPORT="${REPO_ROOT}/${LOGS_DIR}/super_sizes.txt"
PARTS_CSV="$(IFS=,; echo "${PORT_PARTITIONS[*]}")"

# Read super-size from logs/super_sizes.txt if not explicitly passed
if [[ -z "$SUPER_SIZE_BYTES" && -f "$SUPER_REPORT" ]]; then
  RAW_SUPER="$(awk -F= '/^super-size=/{print $2; exit}' "$SUPER_REPORT" || true)"
  if [[ "$RAW_SUPER" =~ ^0x[0-9a-fA-F]+$ ]]; then
    SUPER_SIZE_BYTES="$((RAW_SUPER))"
  elif [[ "$RAW_SUPER" =~ ^[0-9]+$ ]]; then
    SUPER_SIZE_BYTES="$RAW_SUPER"
  fi
fi

if $DRY_RUN; then
  log "DRY-RUN: OTA source   = ${OTA_PATH} ($([[ -f "$OTA_PATH" ]] && echo 'EXISTS' || echo 'NOT YET PLACED'))"
  log "DRY-RUN: Output dir   = ${DEST_DIR}"
  log "DRY-RUN: Partitions   = ${PARTS_CSV}"
  log "DRY-RUN: Command      = payload-dumper-go -p ${PARTS_CSV} -o ${DEST_DIR} ${OTA_PATH}"
  if [[ -n "$SUPER_SIZE_BYTES" ]]; then
    log "DRY-RUN: Super budget = ${SUPER_SIZE_BYTES} bytes"
  else
    log "DRY-RUN: Super budget = unknown (run 01_check_device.sh in fastbootd or pass --super-size <bytes>)"
  fi
  exit 0
fi

# Allow local user binary path without modifying system PATH
export PATH="${HOME}/.local/bin:${PATH}"

command -v payload-dumper-go >/dev/null 2>&1 || die "payload-dumper-go not found. Install it first."
[[ -f "$OTA_PATH" ]] || die "Pixel OTA zip not found at ${OTA_PATH}"

mkdir -p "$DEST_DIR"
log "Extracting [${PARTS_CSV}] from ${OTA_PATH} -> ${DEST_DIR}"
payload-dumper-go -p "$PARTS_CSV" -o "$DEST_DIR" "$OTA_PATH"

TOTAL_BYTES=0
log "Extracted image sizes:"
for part in "${PORT_PARTITIONS[@]}"; do
  img="${DEST_DIR}/${part}.img"
  [[ -f "$img" ]] || die "Expected image missing after extraction: ${img}"
  sz="$(stat -c%s "$img")"
  TOTAL_BYTES=$((TOTAL_BYTES + sz))
  log "  ${part}.img: ${sz} bytes ($((sz / 1024 / 1024)) MiB)"
done

log "Combined ported partition size: ${TOTAL_BYTES} bytes ($((TOTAL_BYTES / 1024 / 1024)) MiB)"
if [[ -n "$SUPER_SIZE_BYTES" ]]; then
  REMAINING=$((SUPER_SIZE_BYTES - TOTAL_BYTES))
  log "Device super partition budget: ${SUPER_SIZE_BYTES} bytes ($((SUPER_SIZE_BYTES / 1024 / 1024)) MiB)"
  log "Remaining budget for base/other partitions: ${REMAINING} bytes ($((REMAINING / 1024 / 1024)) MiB)"
  if (( TOTAL_BYTES >= SUPER_SIZE_BYTES )); then
    die "Combined ported images exceed total super partition size!"
  fi
else
  log "NOTE: super partition budget not yet recorded. Run ./scripts/01_check_device.sh in fastbootd."
fi
