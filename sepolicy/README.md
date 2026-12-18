# `sepolicy/` — CIL & `.te` Patches for `nuwa` Port

Store SELinux policy fixes gathered from `logs/bootlog.txt` (`avc: denied` entries) after the first Slot A bring-up boot.

Workflow:
1. Boot Slot A with `ro.boot.selinux=permissive` (configured in `props/build_prop_patch.txt`).
2. Capture logs: `adb logcat -b all > logs/bootlog.txt`
3. Extract denials: `grep "avc: denied" logs/bootlog.txt | sort -u > logs/avc_denials.txt`
4. Write minimal `.cil` rules here targeting `system_ext/etc/selinux/mapping/` or `product/etc/selinux/`.
5. Once clean, set `ENABLE_SELINUX_PERMISSIVE="false"` in `config/nuwa.env` and re-test enforcing mode.
