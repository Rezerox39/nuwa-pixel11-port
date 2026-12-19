#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LOGS_ROOT="${REPO_ROOT}/logs"

AUTO_REBOOT=true
WAIT_TIMEOUT=180
TRIGGER_RECOVERY=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-reboot) AUTO_REBOOT=false; shift ;;
    --reboot-to-recovery) TRIGGER_RECOVERY=true; shift ;;
    --timeout) WAIT_TIMEOUT="${2:-180}"; shift 2 ;;
    --dry-run)
      echo "[07_pull_twrp_logs] DRY-RUN: Would wait for TWRP/recovery adb, pull pstore/ramoops/mtdoops/dsu listings read-only, save to logs/twrp_capture_<ts>/ and logs/dsu_ramoops.txt, then reboot to Slot B."
      exit 0
      ;;
    *)
      echo "[07_pull_twrp_logs] ERROR: Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

TS="$(date +%Y%m%d_%H%M%S)"
OUT_DIR="${LOGS_ROOT}/twrp_capture_${TS}"
mkdir -p "$OUT_DIR"

log() { printf '[07_pull_twrp_logs] %s\n' "$*"; }

if $TRIGGER_RECOVERY; then
  log "Rebooting phone into TWRP recovery..."
  adb reboot recovery
fi

log "Waiting up to ${WAIT_TIMEOUT}s for device in recovery mode (offline-safe, read-only)..."
ELAPSED=0
MODE=""
while (( ELAPSED < WAIT_TIMEOUT )); do
  MODE="$(adb devices | awk 'NR>1 && $2 ~ /^(recovery|device)$/ {print $2; exit}')"
  if [[ "$MODE" == "recovery" ]]; then
    log "Connected in recovery mode!"
    break
  fi
  sleep 2
  ELAPSED=$((ELAPSED + 2))
done

if [[ "$MODE" != "recovery" ]]; then
  log "ERROR: Timed out waiting for recovery mode (last seen: '${MODE:-none}')."
  exit 1
fi

log "Collecting read-only diagnostics into: ${OUT_DIR}"

# 1. pstore / ramoops
adb shell "ls -la /sys/fs/pstore/" > "${OUT_DIR}/pstore_ls.txt" 2>&1 || true
adb shell "cat /sys/fs/pstore/console-ramoops-0" > "${OUT_DIR}/console-ramoops-0.txt" 2>&1 || true
adb shell "cat /sys/fs/pstore/console-ramoops" > "${OUT_DIR}/console-ramoops.txt" 2>&1 || true
adb shell "for f in /sys/fs/pstore/dmesg-ramoops-*; do [ -f \"\$f\" ] && echo \"=== \$f ===\" && cat \"\$f\"; done" > "${OUT_DIR}/dmesg-ramoops.txt" 2>&1 || true

# 2. last_kmsg & current dmesg
adb shell "cat /proc/last_kmsg" > "${OUT_DIR}/last_kmsg.txt" 2>&1 || true
adb shell "dmesg" > "${OUT_DIR}/dmesg.txt" 2>&1 || true

# 3. mtdoops raw partition (/dev/block/sda16, 2 MiB, strictly read-only)
log "Reading /dev/block/sda16 (mtdoops, read-only)..."
adb exec-out "dd if=/dev/block/sda16 bs=1M count=2 2>/dev/null" > "${OUT_DIR}/mtdoops_sda16.bin" || true
if [[ -s "${OUT_DIR}/mtdoops_sda16.bin" ]]; then
  strings -n 8 "${OUT_DIR}/mtdoops_sda16.bin" > "${OUT_DIR}/mtdoops_strings.txt" 2>/dev/null || true
fi

# 4. DSU state listing (read-only)
adb shell "ls -laR /data/gsi/ 2>&1 || true" > "${OUT_DIR}/gsi_ls.txt" 2>&1 || true
adb shell "ls -la /dev/block/mapper/ 2>&1 || true" > "${OUT_DIR}/mapper_ls.txt" 2>&1 || true

# 5. Recovery logs & pre-init Slot A /cache/slot_a_kmsg.txt
adb shell "cat /tmp/recovery.log" > "${OUT_DIR}/recovery.log" 2>&1 || true
adb shell "mount /cache 2>/dev/null || true; cat /cache/slot_a_kmsg.txt 2>/dev/null || true" > "${OUT_DIR}/slot_a_kmsg.txt" 2>&1 || true

# 6. Consolidate best available ramoops/panic log into logs/dsu_ramoops.txt
SUMMARY_FILE="${LOGS_ROOT}/dsu_ramoops.txt"
{
  echo "# nuwa DSU crash capture (${TS})"
  echo "# Source dir: ${OUT_DIR}"
  echo ""
  echo "=== /sys/fs/pstore/ ==="
  cat "${OUT_DIR}/pstore_ls.txt"
  echo ""
  if [[ -s "${OUT_DIR}/console-ramoops-0.txt" ]]; then
    echo "=== console-ramoops-0 (tail 250) ==="
    tail -n 250 "${OUT_DIR}/console-ramoops-0.txt"
  elif [[ -s "${OUT_DIR}/dmesg-ramoops.txt" ]]; then
    echo "=== dmesg-ramoops (tail 250) ==="
    tail -n 250 "${OUT_DIR}/dmesg-ramoops.txt"
  elif [[ -s "${OUT_DIR}/mtdoops_strings.txt" ]]; then
    echo "=== mtdoops_strings (tail 250) ==="
    tail -n 250 "${OUT_DIR}/mtdoops_strings.txt"
  else
    echo "(no ramoops or mtdoops text captured)"
  fi
} > "$SUMMARY_FILE"

log "Saved consolidated summary to: ${SUMMARY_FILE}"
log "Directory sizes:"
ls -lh "$OUT_DIR"

log "=== QUICK PANIC / FATAL / INIT SCAN ==="
grep -inE "panic|oops|fatal|avc: denied|selinux|secilc|init:.*fail|reboot|watchdog|erofs|verity|dynsystem|apexd" \
  "${OUT_DIR}/console-ramoops-0.txt" "${OUT_DIR}/dmesg-ramoops.txt" "${OUT_DIR}/mtdoops_strings.txt" 2>/dev/null | tail -n 60 || true

if $AUTO_REBOOT; then
  log "Rebooting phone back to normal Android (Slot B)..."
  adb reboot
else
  log "--no-reboot set; leaving phone in TWRP."
fi

log "DONE! Share logs/dsu_ramoops.txt once back online."
