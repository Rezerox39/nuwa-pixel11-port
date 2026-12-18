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

log() { printf '[03_patch_pixel] %s\n' "$*"; }
die() { printf '[03_patch_pixel] ERROR: %s\n' "$*" >&2; exit 1; }

SRC_DIR="${REPO_ROOT}/${PIXEL_IMGS_DIR}"
UNPACK_DIR="${REPO_ROOT}/${PIXEL_UNPACK_DIR}"
OUT_ABS="${REPO_ROOT}/${OUT_DIR}"
PROPS_FILE="${REPO_ROOT}/props/build_prop_patch.txt"
OVERLAYS_DIR="${REPO_ROOT}/overlays"

apply_prop_patch() {
  local target_prop="$1"
  local patch_file="$2"
  local count=0

  [[ -f "$target_prop" ]] || die "Target build.prop not found: ${target_prop}"
  [[ -f "$patch_file" ]] || die "Patch file not found: ${patch_file}"

  while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
    # Strip CR and skip comments/empty lines
    local line="${raw_line%$'\r'}"
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
    [[ "$line" == *=* ]] || { log "Skipping malformed prop line: ${line}"; continue; }

    local key="${line%%=*}"
    local val="${line#*=}"

    # Respect ENABLE_SELINUX_PERMISSIVE toggle in config/nuwa.env
    if [[ "$key" == "ro.boot.selinux" && "${ENABLE_SELINUX_PERMISSIVE}" != "true" ]]; then
      log "Skipping ro.boot.selinux (ENABLE_SELINUX_PERMISSIVE=${ENABLE_SELINUX_PERMISSIVE})"
      continue
    fi

    if grep -qE "^${key}=" "$target_prop"; then
      sed -i "s|^${key}=.*|${key}=${val}|" "$target_prop"
    else
      printf '%s=%s\n' "$key" "$val" >> "$target_prop"
    fi
    count=$((count + 1))
  done < "$patch_file"

  log "Applied ${count} property overrides to ${target_prop}"
}

if $DRY_RUN; then
  log "=== DRY-RUN MODE (no images will be modified) ==="
  log "Source images dir : ${SRC_DIR}"
  log "Unpack scratch dir: ${UNPACK_DIR}"
  log "Output sparse dir : ${OUT_ABS}"
  log "EROFS compression : ${EROFS_COMPRESSION}"
  log "SELinux permissive: ${ENABLE_SELINUX_PERMISSIVE}"
  log ""
  log "1) Input image status:"
  for part in "${PORT_PARTITIONS[@]}"; do
    img="${SRC_DIR}/${part}.img"
    log "   - ${img}: $([[ -f "$img" ]] && echo 'EXISTS' || echo 'MISSING (place via 02_unpack_pixel.sh)')"
  done
  log ""
  log "2) Tensor / EdgeTPU blocker patterns to strip/stub in system_ext & product:"
  for pat in "${TENSOR_BLOCKER_PATTERNS[@]}"; do
    log "   - ${pat}"
  done
  log ""
  log "3) Props patch file: ${PROPS_FILE} ($([[ -f "$PROPS_FILE" ]] && echo 'EXISTS' || echo 'MISSING'))"
  if [[ -f "$PROPS_FILE" ]]; then
    grep -vE '^[[:space:]]*(#|$)' "$PROPS_FILE" | while IFS= read -r l; do
      if [[ "$l" == ro.boot.selinux=* && "${ENABLE_SELINUX_PERMISSIVE}" != "true" ]]; then
        log "   - [SKIPPED] ${l}"
      else
        log "   - ${l}"
      fi
    done
  fi
  log ""
  log "4) Overlay APKs queued from ${OVERLAYS_DIR}:"
  mapfile -t OVERLAY_APKS < <(find "$OVERLAYS_DIR" -type f -name '*.apk' | sort)
  if [[ ${#OVERLAY_APKS[@]} -eq 0 ]]; then
    log "   - (none yet — add compiled nuwa RRO APKs under overlays/)"
  else
    for apk in "${OVERLAY_APKS[@]}"; do
      log "   - ${apk} -> product/overlay/$(basename "$apk")"
    done
  fi
  log ""
  log "5) Planned outputs:"
  for part in "${PORT_PARTITIONS[@]}"; do
    log "   - ${OUT_ABS}/${part}.img (sparse EROFS)"
  done
  log "=== DRY-RUN COMPLETE ==="
  exit 0
fi

for tool in fsck.erofs mkfs.erofs img2simg; do
  command -v "$tool" >/dev/null 2>&1 || die "${tool} not found in PATH"
done

for part in "${PORT_PARTITIONS[@]}"; do
  [[ -f "${SRC_DIR}/${part}.img" ]] || die "Missing source image: ${SRC_DIR}/${part}.img"
done

mkdir -p "$UNPACK_DIR" "$OUT_ABS"

for part in "${PORT_PARTITIONS[@]}"; do
  src_img="${SRC_DIR}/${part}.img"
  work_tree="${UNPACK_DIR}/${part}"
  raw_out="${UNPACK_DIR}/${part}.raw.img"
  sparse_out="${OUT_ABS}/${part}.img"

  rm -rf "$work_tree" "$raw_out"
  mkdir -p "$work_tree"

  log "Extracting EROFS: ${src_img} -> ${work_tree}"
  fsck.erofs --extract="$work_tree" "$src_img"

  # Strip Tensor/EdgeTPU blockers from system_ext & product
  if [[ "$part" == "system_ext" || "$part" == "product" ]]; then
    for pat in "${TENSOR_BLOCKER_PATTERNS[@]}"; do
      # Expand glob safely inside work_tree
      shopt -s nullglob
      matches=( "${work_tree}"/${pat} )
      shopt -u nullglob
      for m in "${matches[@]}"; do
        if [[ "$m" == *.rc ]]; then
          log "Disabling Tensor/EdgeTPU init rc: ${m#"${work_tree}"/}"
          sed -i 's/^[[:space:]]*service /# DISABLED_NUWA service /' "$m"
          mv "$m" "${m}.disabled"
        else
          log "Removing Tensor/EdgeTPU blocker: ${m#"${work_tree}"/}"
          rm -rf "$m"
        fi
      done
    done
  fi

  # Apply build.prop overrides to system partition
  if [[ "$part" == "system" ]]; then
    if [[ -f "${work_tree}/system/build.prop" ]]; then
      apply_prop_patch "${work_tree}/system/build.prop" "$PROPS_FILE"
    elif [[ -f "${work_tree}/build.prop" ]]; then
      apply_prop_patch "${work_tree}/build.prop" "$PROPS_FILE"
    else
      die "Could not locate build.prop in unpacked system tree: ${work_tree}"
    fi
  fi

  # Inject nuwa RRO overlay APKs into product/overlay/
  if [[ "$part" == "product" ]]; then
    mapfile -t OVERLAY_APKS < <(find "$OVERLAYS_DIR" -type f -name '*.apk' | sort)
    if [[ ${#OVERLAY_APKS[@]} -gt 0 ]]; then
      mkdir -p "${work_tree}/overlay"
      for apk in "${OVERLAY_APKS[@]}"; do
        dest="${work_tree}/overlay/$(basename "$apk")"
        log "Injecting overlay: $(basename "$apk") -> product/overlay/"
        cp -f "$apk" "$dest"
        chmod 0644 "$dest"
      done
    else
      log "No overlay APKs found in ${OVERLAYS_DIR}; skipping injection hook."
    fi
  fi

  log "Repacking EROFS: ${work_tree} -> ${raw_out}"
  mkfs.erofs -z "${EROFS_COMPRESSION}" --mount-point="/${part}" "$raw_out" "$work_tree"

  if [[ -f "$sparse_out" && "${OVERWRITE_OUT}" != "true" ]]; then
    die "Output already exists and OVERWRITE_OUT!=true: ${sparse_out}"
  fi

  log "Converting to sparse image: ${raw_out} -> ${sparse_out}"
  img2simg "$raw_out" "$sparse_out"
  rm -f "$raw_out"

  log "OK: ${sparse_out} ($(stat -c%s "$sparse_out") bytes)"
done

log "All patched sparse EROFS images written to ${OUT_ABS}"
