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


# Manifest-driven uninstall removes registered modules, including future modules, only.
manifest_dir="$work/manifest-install"
manifest_bin="$work/manifest-bin"
mkdir -p "$manifest_dir/lib/plugins" "$manifest_dir/logs" "$manifest_bin"
printf 'menu\n' > "$manifest_dir/menu.sh"
printf 'registered future module\n' > "$manifest_dir/lib/plugins/future.sh"
printf 'unregistered user file\n' > "$manifest_dir/lib/user-data.txt"
printf 'menu.sh\nlib/plugins/future.sh\n' > "$manifest_dir/.anq-manifest"
printf 'launcher\n' > "$manifest_bin/anq"
printf 'UNINSTALL ANQ\n' | ANQ_INSTALL_DIR="$manifest_dir" ANQ_BIN_DIR="$manifest_bin" bash "$ROOT_DIR/uninstall.sh" >/dev/null
[[ ! -e "$manifest_dir/menu.sh" && ! -e "$manifest_dir/lib/plugins/future.sh" && ! -e "$manifest_bin/anq" ]] || {
  echo "FAIL: manifest uninstall left registered program files" >&2; exit 1;
}
[[ -f "$manifest_dir/lib/user-data.txt" ]] || {
  echo "FAIL: manifest uninstall removed unregistered user data" >&2; exit 1;
}

# A malformed manifest must stop uninstall before deleting any target.
bad_dir="$work/bad-manifest-install"
bad_bin="$work/bad-manifest-bin"
mkdir -p "$bad_dir/lib" "$bad_bin"
printf 'protected menu\n' > "$bad_dir/menu.sh"
printf '../outside\n' > "$bad_dir/.anq-manifest"
printf 'launcher\n' > "$bad_bin/anq"
if printf 'UNINSTALL ANQ\n' | ANQ_INSTALL_DIR="$bad_dir" ANQ_BIN_DIR="$bad_bin" bash "$ROOT_DIR/uninstall.sh" >/dev/null 2>&1; then
  echo "FAIL: uninstaller accepted path traversal manifest" >&2; exit 1
fi
[[ -f "$bad_dir/menu.sh" && -f "$bad_bin/anq" ]] || {
  echo "FAIL: invalid manifest caused partial uninstall" >&2; exit 1;
}
printf 'menu.sh\nmenu.sh\n' > "$bad_dir/.anq-manifest"
if printf 'UNINSTALL ANQ\n' | ANQ_INSTALL_DIR="$bad_dir" ANQ_BIN_DIR="$bad_bin" bash "$ROOT_DIR/uninstall.sh" >/dev/null 2>&1; then
  echo "FAIL: uninstaller accepted duplicate manifest entries" >&2; exit 1
fi

# A deletion failure midway through uninstall must restore files already removed.
txn_dir="$work/transactional-install"
txn_bin="$work/transactional-bin"
txn_mock="$work/transactional-mock"
mkdir -p "$txn_dir/lib" "$txn_bin" "$txn_mock"
printf "menu before\n" > "$txn_dir/menu.sh"
printf "module before\n" > "$txn_dir/lib/plugin.sh"
printf "launcher before\n" > "$txn_bin/anq"
printf "menu.sh\nlib/plugin.sh\n" > "$txn_dir/.anq-manifest"
cat > "$txn_mock/rm" <<'MOCK'
#!/usr/bin/env bash
count=0
[[ -f "$ANQ_RM_COUNT_FILE" ]] && read -r count < "$ANQ_RM_COUNT_FILE"
count=$((count + 1))
printf "%s\n" "$count" > "$ANQ_RM_COUNT_FILE"
[[ "$count" != 2 ]] || exit 77
exec /bin/rm "$@"
MOCK
chmod +x "$txn_mock/rm"
if printf "UNINSTALL ANQ\n" | PATH="$txn_mock:$PATH" ANQ_RM_COUNT_FILE="$work/rm-count" ANQ_INSTALL_DIR="$txn_dir" ANQ_BIN_DIR="$txn_bin" bash "$ROOT_DIR/uninstall.sh" >/dev/null 2>&1; then
  echo "FAIL: uninstaller ignored injected deletion failure" >&2; exit 1
fi
[[ "$(cat "$txn_dir/menu.sh")" == "menu before" && "$(cat "$txn_dir/lib/plugin.sh")" == "module before" && "$(cat "$txn_bin/anq")" == "launcher before" && -f "$txn_dir/.anq-manifest" ]] || {
  echo "FAIL: uninstall rollback did not restore all owned files" >&2; exit 1;
}
# If uninstall rollback also fails, preserve the private transaction snapshot.
bad_txn_dir="$work/rollback-failed-install"
bad_txn_bin="$work/rollback-failed-bin"
bad_txn_mock="$work/rollback-failed-mock"
bad_tmp="$work/rollback-failed-tmp"
mkdir -p "$bad_txn_dir/lib" "$bad_txn_bin" "$bad_txn_mock" "$bad_tmp"
printf "old menu\n" > "$bad_txn_dir/menu.sh"
printf "old module\n" > "$bad_txn_dir/lib/plugin.sh"
printf "old launcher\n" > "$bad_txn_bin/anq"
printf "menu.sh\nlib/plugin.sh\n" > "$bad_txn_dir/.anq-manifest"
cat > "$bad_txn_mock/rm" <<'MOCK'
#!/usr/bin/env bash
count=0
[[ -f "$ANQ_RM_COUNT_FILE" ]] && read -r count < "$ANQ_RM_COUNT_FILE"
count=$((count + 1))
printf "%s\n" "$count" > "$ANQ_RM_COUNT_FILE"
[[ "$count" != 2 ]] || exit 78
exec /bin/rm "$@"
MOCK
cat > "$bad_txn_mock/mv" <<'MOCK'
#!/usr/bin/env bash
exit 79
MOCK
chmod +x "$bad_txn_mock/rm" "$bad_txn_mock/mv"
if printf "UNINSTALL ANQ\n" | TMPDIR="$bad_tmp" PATH="$bad_txn_mock:$PATH" ANQ_RM_COUNT_FILE="$work/rm-fail-count" ANQ_INSTALL_DIR="$bad_txn_dir" ANQ_BIN_DIR="$bad_txn_bin" bash "$ROOT_DIR/uninstall.sh" >/dev/null 2>&1; then
  echo "FAIL: uninstaller ignored injected rollback failure" >&2; exit 1
fi
preserved_txn="$(find "$bad_tmp" -mindepth 1 -maxdepth 1 -type d -name "anq-uninstall.*" -print -quit)"
[[ -n "$preserved_txn" && -f "$preserved_txn/0" && "$(cat "$preserved_txn/0")" == "old menu" ]] || {
  echo "FAIL: uninstall rollback failure did not preserve the original snapshot" >&2; exit 1;
}
echo "PASS: uninstaller requires exact confirmation, removes only owned files, preserves data, and rejects symlinks"
