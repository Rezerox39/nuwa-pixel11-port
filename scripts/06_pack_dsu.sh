#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=../config/nuwa.env
source "${REPO_ROOT}/config/nuwa.env"

DRY_RUN=false
MERGE_SINGLE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --merge-single) MERGE_SINGLE=true; shift ;;
    *) printf '[06_pack_dsu] ERROR: Unknown argument: %s\n' "$1" >&2; exit 1 ;;
  esac
done

log() { printf '[06_pack_dsu] %s\n' "$*"; }
die() { printf '[06_pack_dsu] ERROR: %s\n' "$*" >&2; exit 1; }

OUT_ABS="${REPO_ROOT}/${OUT_DIR}"
STAGE_DIR="${REPO_ROOT}/${WORK_DIR}/dsu_stage"
UNPACK_DIR="${REPO_ROOT}/${PIXEL_UNPACK_DIR}"

if $MERGE_SINGLE; then
  ZIP_OUT="${OUT_ABS}/pixel11-nuwa-dsu-single.zip"
else
  ZIP_OUT="${OUT_ABS}/pixel11-nuwa-dsu.zip"
fi

is_sparse() {
  local f="$1"
  # Android sparse image magic: 0xED26FF3A (little-endian bytes: 3a ff 26 ed)
  local magic
  magic="$(od -An -tx1 -N4 "$f" | tr -d ' \n')"
  [[ "$magic" == "3aff26ed" ]]
}

if $DRY_RUN; then
  log "=== DRY-RUN MODE ==="
  log "Mode          : $($MERGE_SINGLE && echo 'merge-single (system.img only)' || echo 'multi-partition (system, system_ext, product)')"
  log "Staging dir   : ${STAGE_DIR}"
  log "Output zip    : ${ZIP_OUT}"
  for part in "${PORT_PARTITIONS[@]}"; do
    img="${OUT_ABS}/${part}.img"
    if [[ -f "$img" ]]; then
      sparse_lbl="raw"
      is_sparse "$img" && sparse_lbl="sparse (will convert via simg2img)"
      log "  - ${part}.img: EXISTS ($(stat -c%s "$img") bytes, ${sparse_lbl})"
    else
      log "  - ${part}.img: MISSING"
    fi
  done
  log "Note: DSU runs inside userdata; Slot B (_b) and super remain 100% untouched."
  exit 0
fi

for tool in simg2img zip unzip; do
  command -v "$tool" >/dev/null 2>&1 || die "${tool} not found in PATH"
done

rm -rf "$STAGE_DIR" "$ZIP_OUT"
mkdir -p "$STAGE_DIR" "$OUT_ABS"

if $MERGE_SINGLE; then
  command -v mkfs.erofs >/dev/null 2>&1 || die "mkfs.erofs not found in PATH"
  for part in "${PORT_PARTITIONS[@]}"; do
    [[ -d "${UNPACK_DIR}/${part}" ]] || die "Missing unpacked tree for --merge-single: ${UNPACK_DIR}/${part} (run 03_patch_pixel.sh first)"
  done

  MERGED="${STAGE_DIR}/merged_system"
  log "Preparing merged single system tree -> ${MERGED}"
  cp -a "${UNPACK_DIR}/system" "$MERGED"

  for extra in system_ext product; do
    # Remove top-level symlink or empty mountpoint and replace with actual contents
    target="${MERGED}/${extra}"
    rm -rf "$target"
    mkdir -p "$target"
    cp -a "${UNPACK_DIR}/${extra}/." "$target/"
    # Ensure SAR symlink under /system/<extra> points to /<extra>
    if [[ -d "${MERGED}/system" ]]; then
      rm -rf "${MERGED}/system/${extra}"
      ln -s "/${extra}" "${MERGED}/system/${extra}"
    fi
    log "Merged ${extra} into single system tree."
  done

  log "Building merged raw EROFS system.img..."
  mkfs.erofs -z "${EROFS_COMPRESSION}" --mount-point="/system" "${STAGE_DIR}/system.img" "$MERGED"
  rm -rf "$MERGED"
else
  for part in "${PORT_PARTITIONS[@]}"; do
    src="${OUT_ABS}/${part}.img"
    dst="${STAGE_DIR}/${part}.img"
    [[ -f "$src" ]] || die "Missing patched image: ${src} (run 03_patch_pixel.sh first)"
    if is_sparse "$src"; then
      log "Unsparsing ${part}.img via simg2img -> raw EROFS"
      simg2img "$src" "$dst"
    else
      log "Copying raw ${part}.img"
      cp -f --reflink=auto "$src" "$dst"
    fi
    log "  ${part}.img raw size: $(stat -c%s "$dst") bytes"
  done
fi

log "Creating DSU zip (store mode -0 for fast gsid streaming): ${ZIP_OUT}"
(
  cd "$STAGE_DIR"
  zip -0 -r "$ZIP_OUT" ./*.img
)

rm -rf "$STAGE_DIR"
log "OK: ${ZIP_OUT} ($(stat -c%s "$ZIP_OUT") bytes)"
unzip -l "$ZIP_OUT"
