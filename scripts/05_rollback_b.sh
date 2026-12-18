#!/usr/bin/env bash
set -euo pipefail

DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=true
fi

log() { printf '[05_rollback_b] %s\n' "$*"; }
die() { printf '[05_rollback_b] ERROR: %s\n' "$*" >&2; exit 1; }

if $DRY_RUN; then
  log "DRY-RUN: Would execute: fastboot --set-active=b && fastboot reboot"
  exit 0
fi

command -v fastboot >/dev/null 2>&1 || die "fastboot not found in PATH"

log "Switching active slot back to protected Slot B (PixelOS lifeline) and rebooting..."
fastboot --set-active=b && fastboot reboot
