#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
install_dir="$work/opt/anq"
bin_dir="$work/bin"
mkdir -p "$install_dir/lib" "$install_dir/logs" "$install_dir/backups" "$bin_dir"
printf 'menu\n' > "$install_dir/menu.sh"
printf 'ssh\n' > "$install_dir/lib/ssh_auth.sh"
printf 'transaction\n' > "$install_dir/lib/ssh_transaction.sh"
printf 'firewall\n' > "$install_dir/lib/firewall_audit.sh"
printf 'fail2ban\n' > "$install_dir/lib/fail2ban_audit.sh"
printf 'user module\n' > "$install_dir/lib/custom.sh"
printf 'log\n' > "$install_dir/logs/keep.log"
printf 'backup\n' > "$install_dir/backups/keep.tar.gz"
printf '#!/bin/sh\n' > "$bin_dir/anq"
chmod +x "$bin_dir/anq"

if printf 'no\n' | ANQ_INSTALL_DIR="$install_dir" ANQ_BIN_DIR="$bin_dir" bash "$ROOT_DIR/uninstall.sh" >/dev/null 2>&1; then
  echo "FAIL: uninstall accepted an incorrect confirmation" >&2; exit 1
fi
[[ -f "$install_dir/menu.sh" && -f "$bin_dir/anq" ]] || { echo "FAIL: cancelled uninstall changed files" >&2; exit 1; }

printf 'UNINSTALL ANQ\n' | ANQ_INSTALL_DIR="$install_dir" ANQ_BIN_DIR="$bin_dir" bash "$ROOT_DIR/uninstall.sh" >/dev/null
for f in menu.sh lib/ssh_auth.sh lib/ssh_transaction.sh lib/firewall_audit.sh lib/fail2ban_audit.sh; do
  [[ ! -e "$install_dir/$f" ]] || { echo "FAIL: owned file remains: $f" >&2; exit 1; }
done
[[ ! -e "$bin_dir/anq" ]] || { echo "FAIL: launcher remains" >&2; exit 1; }
[[ -f "$install_dir/lib/custom.sh" && -f "$install_dir/logs/keep.log" && -f "$install_dir/backups/keep.tar.gz" ]] || {
  echo "FAIL: uninstaller removed unknown files or user data" >&2; exit 1;
}

# A symlink in an owned path must abort before deleting any file.
mkdir -p "$work/unsafe" "$work/symlink-install/lib" "$work/symlink-bin"
printf 'untouched\n' > "$work/unsafe/target"
ln -s "$work/unsafe/target" "$work/symlink-install/menu.sh"
printf 'launcher\n' > "$work/symlink-bin/anq"
if printf 'UNINSTALL ANQ\n' | ANQ_INSTALL_DIR="$work/symlink-install" ANQ_BIN_DIR="$work/symlink-bin" bash "$ROOT_DIR/uninstall.sh" >/dev/null 2>&1; then
  echo "FAIL: uninstaller accepted a symlink target" >&2; exit 1
fi
[[ -L "$work/symlink-install/menu.sh" && -f "$work/symlink-bin/anq" && "$(cat "$work/unsafe/target")" == untouched ]] || {
  echo "FAIL: symlink rejection did not leave all files untouched" >&2; exit 1;
}


# A symlinked module directory must also abort before touching external files.
mkdir -p "$work/symlink-lib-install" "$work/symlink-lib-bin" "$work/external-lib"
printf 'external module\n' > "$work/external-lib/ssh_auth.sh"
ln -s "$work/external-lib" "$work/symlink-lib-install/lib"
printf 'launcher\n' > "$work/symlink-lib-bin/anq"
if printf 'UNINSTALL ANQ\n' | ANQ_INSTALL_DIR="$work/symlink-lib-install" ANQ_BIN_DIR="$work/symlink-lib-bin" bash "$ROOT_DIR/uninstall.sh" >/dev/null 2>&1; then
  echo "FAIL: uninstaller accepted a symlinked module directory" >&2; exit 1
fi
[[ -f "$work/external-lib/ssh_auth.sh" && -f "$work/symlink-lib-bin/anq" ]] || {
  echo "FAIL: symlinked module directory rejection modified external files" >&2; exit 1;
}

echo "PASS: uninstaller requires exact confirmation, removes only owned files, preserves data, and rejects symlinks"
