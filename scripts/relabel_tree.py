#!/usr/bin/env python3
"""
Apply Android SELinux file_contexts (security.selinux xattr) and baseline
Android uid:gid ownership to an unpacked partition tree.
Must be run inside `fakeroot` (or as root) so chown/setxattr persist for mkfs.erofs.
"""
import os
import re
import stat
import sys


def load_file_contexts(fc_paths):
    rules = []
    for path in fc_paths:
        if not os.path.isfile(path):
            continue
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            for raw in f:
                line = raw.strip()
                if not line or line.startswith("#"):
                    continue
                parts = line.split()
                if len(parts) < 2:
                    continue
                pattern = parts[0]
                if len(parts) >= 3 and parts[1].startswith("-"):
                    ftype = parts[1]
                    ctx = parts[2]
                else:
                    ftype = ""
                    ctx = parts[1]
                if ctx == "<<none>>":
                    continue
                try:
                    # Android file_contexts regexes are full-path anchored
                    rx = re.compile(f"^(?:{pattern})$")
                except re.error:
                    continue
                rules.append((rx, ftype, ctx))
    # Android selabel evaluates last matching rule first (most specific wins)
    rules.reverse()
    return rules


def mode_to_ftype(st_mode):
    if stat.S_ISREG(st_mode):
        return "--"
    if stat.S_ISDIR(st_mode):
        return "-d"
    if stat.S_ISLNK(st_mode):
        return "-l"
    if stat.S_ISCHR(st_mode):
        return "-c"
    if stat.S_ISBLK(st_mode):
        return "-b"
    if stat.S_ISSOCK(st_mode):
        return "-s"
    if stat.S_ISFIFO(st_mode):
        return "-p"
    return ""


def match_context(rules, rel_path, ftype, default_ctx):
    for rx, rtype, ctx in rules:
        if rtype and rtype != ftype:
            continue
        if rx.match(rel_path):
            return ctx
    return default_ctx


def apply_labels(root_dir, mount_prefix, fc_paths, default_ctx="u:object_r:system_file:s0"):
    rules = load_file_contexts(fc_paths)
    if not rules:
        print(f"[relabel_tree] WARNING: no file_contexts rules loaded from {fc_paths}", file=sys.stderr)

    prefix = mount_prefix.rstrip("/")
    labeled = 0
    errors = 0

    def handle_entry(full_path):
        nonlocal labeled, errors
        rel = os.path.relpath(full_path, root_dir)
        if rel == ".":
            android_path = prefix if prefix else "/"
        else:
            android_path = f"{prefix}/{rel}" if prefix else f"/{rel}"

        try:
            st = os.lstat(full_path)
        except OSError:
            errors += 1
            return

        ftype = mode_to_ftype(st.st_mode)
        ctx = match_context(rules, android_path, ftype, default_ctx)

        # Baseline Android fs_config ownership:
        #   - files/dirs in */bin or */xbin -> root:shell (0:2000)
        #   - everything else -> root:root (0:0)
        if re.search(r"/(?:bin|xbin)(?:/|$)", android_path):
            uid, gid = 0, 2000
        else:
            uid, gid = 0, 0

        try:
            os.lchown(full_path, uid, gid)
        except OSError:
            errors += 1

        try:
            os.setxattr(
                full_path,
                b"security.selinux",
                ctx.encode("utf-8") + b"\x00",
                follow_symlinks=False,
            )
            labeled += 1
        except OSError:
            errors += 1

    handle_entry(root_dir)
    for dirpath, dirnames, filenames in os.walk(root_dir, followlinks=False):
        for name in dirnames:
            handle_entry(os.path.join(dirpath, name))
        for name in filenames:
            handle_entry(os.path.join(dirpath, name))

    print(
        f"[relabel_tree] {prefix or '/'}: labeled={labeled}, errors={errors}, "
        f"rules={len(rules)}"
    )
    if errors > 0 and labeled == 0:
        sys.exit(1)


if __name__ == "__main__":
    if len(sys.argv) < 4:
        print(
            "Usage: relabel_tree.py <root_dir> <mount_prefix> <default_ctx> [file_contexts...]",
            file=sys.stderr,
        )
        sys.exit(2)
    apply_labels(sys.argv[1], sys.argv[2], sys.argv[4:], sys.argv[3])
