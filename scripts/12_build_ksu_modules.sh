#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=../config/nuwa.env
source "${REPO_ROOT}/config/nuwa.env"

PROD="${REPO_ROOT}/${PIXEL_UNPACK_DIR}/product"
OUT_MODS="${REPO_ROOT}/${OUT_DIR}/ksu_modules"
STAGE="${REPO_ROOT}/${WORK_DIR}/ksu_stage"
DL_DIR="${HOME}/Downloads/pixel11-ksu-modules"

log() { printf '[12_build_ksu_modules] %s\n' "$*"; }
die() { printf '[12_build_ksu_modules] ERROR: %s\n' "$*" >&2; exit 1; }

[[ -d "$PROD" ]] || die "Unpacked Pixel 11 product tree not found at ${PROD}"
command -v zip >/dev/null 2>&1 || die "zip not found in PATH"
command -v python3 >/dev/null 2>&1 || die "python3 not found in PATH"

rm -rf "$OUT_MODS" "$STAGE"
mkdir -p "$OUT_MODS" "$STAGE" "$DL_DIR"

write_module_prop() {
  local dir="$1" id="$2" name="$3" desc="$4"
  cat > "${dir}/module.prop" <<EOF
id=${id}
name=${name}
version=v1.0-DP11.261109.014
versionCode=261109014
author=Rezerox39
description=${desc}
EOF
}

extract_privapp_xml() {
  local src_xml="$1" dst_xml="$2"
  shift 2
  python3 - "$src_xml" "$dst_xml" "$@" <<'PY'
import sys, xml.etree.ElementTree as ET
src, dst = sys.argv[1], sys.argv[2]
keywords = [k.lower() for k in sys.argv[3:]]
tree = ET.parse(src)
root = tree.getroot()
out = ET.Element("permissions")
kept = 0
for elem in root.findall("privapp-permissions"):
    pkg = (elem.attrib.get("package") or "").lower()
    if any(k in pkg for k in keywords):
        out.append(elem)
        kept += 1
if kept > 0:
    ET.indent(out, space="    ")
    ET.ElementTree(out).write(dst, encoding="utf-8", xml_declaration=True)
    print(f"  extracted {kept} privapp-permissions block(s) -> {dst}")
PY
}

pack_module() {
  local id="$1"
  local mdir="${STAGE}/${id}"
  local out_zip="${OUT_MODS}/${id}.zip"
  # Ensure clean permissions for systemless mounting
  find "$mdir" -type d -exec chmod 0755 {} +
  find "$mdir" -type f -exec chmod 0644 {} +
  (cd "$mdir" && zip -r -q "$out_zip" .)
  cp -f "$out_zip" "${DL_DIR}/${id}.zip"
  log "OK: ${out_zip} ($(du -h "$out_zip" | awk '{print $1}'))"
}

PRIVAPP_SRC="${PROD}/etc/permissions/privapp-permissions-google-p.xml"

# ---------------------------------------------------------------------------
# 1. Boot Animation Module
# ---------------------------------------------------------------------------
M="pixel11-bootanim-ksu"
mkdir -p "${STAGE}/${M}/system/product/media"
write_module_prop "${STAGE}/${M}" "$M" \
  "Pixel 11 Pro Boot Animation" \
  "Systemlessly mounts Pixel 11 Pro Beta (DP11.261109.014) bootanimation.zip on nuwa."
cp -f "${PROD}/media/bootanimation.zip" "${STAGE}/${M}/system/product/media/bootanimation.zip"
pack_module "$M"

# ---------------------------------------------------------------------------
# 2. Pixel 11 Audio (Ringtones, Alarms, Notifications, UI Sounds)
# ---------------------------------------------------------------------------
M="pixel11-audio-ksu"
mkdir -p "${STAGE}/${M}/system/product/media"
write_module_prop "${STAGE}/${M}" "$M" \
  "Pixel 11 Pro Sounds & Ringtones" \
  "Systemlessly adds Pixel 11 Pro Beta alarms, notifications, ringtones, and UI sounds."
cp -r "${PROD}/media/audio" "${STAGE}/${M}/system/product/media/audio"
pack_module "$M"

# ---------------------------------------------------------------------------
# 3. Pixel 11 Wallpapers & Live Wallpapers
# ---------------------------------------------------------------------------
M="pixel11-wallpapers-ksu"
mkdir -p "${STAGE}/${M}/system/product"/{app,priv-app,wallpaper,etc/permissions,etc/default-permissions}
write_module_prop "${STAGE}/${M}" "$M" \
  "Pixel 11 Pro Wallpapers Suite" \
  "PixelWallpapers2026, PixelLiveWallpaper, WallpaperEffect, WallpaperAI, WallpaperEmoji, and stock wallpapers."
cp -r "${PROD}/wallpaper/." "${STAGE}/${M}/system/product/wallpaper/"
for app in PixelWallpapers2026 WallpaperAIPrebuilt_10000372 WallpaperEmojiPrebuilt-p26-foldable-wallpaper; do
  [[ -d "${PROD}/app/${app}" ]] && cp -r "${PROD}/app/${app}" "${STAGE}/${M}/system/product/app/"
done
for papp in PixelLiveWallpaperPrebuilt-27000055 WallpaperEffect; do
  [[ -d "${PROD}/priv-app/${papp}" ]] && cp -r "${PROD}/priv-app/${papp}" "${STAGE}/${M}/system/product/priv-app/"
done
[[ -f "${PROD}/etc/default-permissions/default-permissions_wallpapereffect.xml" ]] && \
  cp -f "${PROD}/etc/default-permissions/default-permissions_wallpapereffect.xml" \
        "${STAGE}/${M}/system/product/etc/default-permissions/"
extract_privapp_xml "$PRIVAPP_SRC" \
  "${STAGE}/${M}/system/product/etc/permissions/privapp-permissions-pixel11-wallpapers.xml" \
  wallpapereffect livewallpaper wallpaperai wallpaperemoji pixelwallpaper
pack_module "$M"

# ---------------------------------------------------------------------------
# 4. Pixel 11 Themes, Icons & Apps (Weather, Recorder, SoundPicker)
# ---------------------------------------------------------------------------
M="pixel11-themes-apps-ksu"
mkdir -p "${STAGE}/${M}/system/product"/{app,priv-app,etc/permissions,etc/default-permissions}
write_module_prop "${STAGE}/${M}" "$M" \
  "Pixel 11 Pro Themes & Apps" \
  "PixelThemesStub2026, AiIcons, SoundPicker 3.4, Pixel Weather, and Recorder from DP11.261109.014."
for app in PixelThemesStub2026 AiIconsPrebuilt_26Q4.1 SoundPickerPrebuilt_3.4; do
  [[ -d "${PROD}/app/${app}" ]] && cp -r "${PROD}/app/${app}" "${STAGE}/${M}/system/product/app/"
done
for papp in WeatherPixelPrebuilt_10009803 RecorderPrebuilt_1034036596; do
  [[ -d "${PROD}/priv-app/${papp}" ]] && cp -r "${PROD}/priv-app/${papp}" "${STAGE}/${M}/system/product/priv-app/"
done
for xml in default-permissions_aiicons.xml default-permissions_pixelweather.xml; do
  [[ -f "${PROD}/etc/default-permissions/${xml}" ]] && \
    cp -f "${PROD}/etc/default-permissions/${xml}" "${STAGE}/${M}/system/product/etc/default-permissions/"
done
extract_privapp_xml "$PRIVAPP_SRC" \
  "${STAGE}/${M}/system/product/etc/permissions/privapp-permissions-pixel11-apps.xml" \
  pixelweather weather recorder soundpicker aiicons pixelthemes
pack_module "$M"

rm -rf "$STAGE"
log "All KernelSU-Next / Magisk modules copied to ${DL_DIR}/"
ls -lh "$DL_DIR"
