#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_LOG="${REPO_ROOT}/logs/ramboot_latest.log"

if [[ "${1:-}" == "--dry-run" ]]; then
  echo "[11_test_ramboot_offline] DRY-RUN: Would arm gsi_tool enable -s, reboot to bootloader, fastboot boot out/pixel11-ramboot.img, wait for ADB (Pixel 11 or fallback HyperOS), pull /metadata/ramboot.log via su, and summarize."
  exit 0
fi

log() { printf '[11_test_ramboot_offline] %s\n' "$*"; }

mkdir -p "${REPO_ROOT}/logs"

log "Arming single-boot DSU (-s)..."
adb shell "su -c 'gsi_tool enable -s && gsi_tool status'"

log "Rebooting to bootloader..."
adb reboot bootloader
sleep 5
for i in $(seq 1 20); do
  fb="$(fastboot devices)"
  [[ -n "$fb" ]] && break
  sleep 2
done

log "Booting out/pixel11-ramboot.img from RAM (zero writes to super/Slot A)..."
fastboot boot "${REPO_ROOT}/out/pixel11-ramboot.img"

log "Waiting for device to come back on ADB (Pixel 11, or hold Power to reboot back to HyperOS)..."
adb wait-for-device

log "Connected! Checking active OS and pulling /metadata/ramboot.log..."
adb shell "getprop ro.build.display.id; getprop ro.build.version.release; getprop ro.product.system.brand; su -c 'gsi_tool status'"
adb shell "su -c 'cat /metadata/ramboot.log 2>&1 || true'" > "$OUT_LOG"

log "Saved $(wc -l < "$OUT_LOG") lines to ${OUT_LOG}"
log "=== KEY ERRORS / GSID / INIT LINES ==="
grep -iE "gsi|dsu|erofs|system_gsi|first_stage|init:|avc:|panic|fail|error|drm_log" "$OUT_LOG" | head -n 60 || true
