#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
src="$work/source"
mkdir -p "$src/lib"
cp "$ROOT_DIR/install.sh" "$src/install.sh"
printf '#!/usr/bin/env bash\necho test menu\n' > "$src/menu.sh"
printf '# test module\n' > "$src/lib/test.sh"
chmod 0755 "$src/install.sh" "$src/menu.sh"

ANQ_INSTALL_DIR="$work/opt/anq" ANQ_BIN_DIR="$work/usr/local/bin" bash "$src/install.sh" >/dev/null
[[ -f "$work/opt/anq/menu.sh" && -f "$work/opt/anq/lib/test.sh" ]] || { echo "FAIL: installer omitted application files" >&2; exit 1; }
[[ -x "$work/usr/local/bin/anq" ]] || { echo "FAIL: launcher missing or not executable" >&2; exit 1; }
grep -Fq "$work/opt/anq/menu.sh" "$work/usr/local/bin/anq" || { echo "FAIL: launcher points to wrong install directory" >&2; exit 1; }

printf '# updated module\n' > "$src/lib/test.sh"
ANQ_INSTALL_DIR="$work/opt/anq" ANQ_BIN_DIR="$work/usr/local/bin" bash "$src/install.sh" >/dev/null
grep -Fq 'updated module' "$work/opt/anq/lib/test.sh" || { echo "FAIL: repeat install did not update module" >&2; exit 1; }

mkdir -p "$work/unsafe-target"
ln -s "$work/unsafe-target" "$work/linked-install"
if ANQ_INSTALL_DIR="$work/linked-install" ANQ_BIN_DIR="$work/usr/local/bin" bash "$src/install.sh" >/dev/null 2>&1; then
  echo "FAIL: installer accepted symlink install target" >&2; exit 1
fi

mkdir -p "$work/linked-bin"
ln -s "$work/unsafe-target/payload" "$work/linked-bin/anq"
if ANQ_INSTALL_DIR="$work/opt/anq" ANQ_BIN_DIR="$work/linked-bin" bash "$src/install.sh" >/dev/null 2>&1; then
  echo "FAIL: installer accepted symlink launcher" >&2; exit 1
fi
[[ ! -e "$work/unsafe-target/payload" ]] || { echo "FAIL: symlink launcher target was modified" >&2; exit 1; }

rm -rf "$work/opt/anq/lib"
ln -s "$work/unsafe-target" "$work/opt/anq/lib"
if ANQ_INSTALL_DIR="$work/opt/anq" ANQ_BIN_DIR="$work/usr/local/bin" bash "$src/install.sh" >/dev/null 2>&1; then
  echo "FAIL: installer accepted symlink module directory" >&2; exit 1
fi
[[ ! -e "$work/unsafe-target/test.sh" ]] || { echo "FAIL: symlink module directory target was modified" >&2; exit 1; }

# Launcher quoting must remain valid when the selected installation path contains spaces.
ANQ_INSTALL_DIR="$work/opt with space/anq" ANQ_BIN_DIR="$work/bin with space" bash "$src/install.sh" >/dev/null
out="$("$work/bin with space/anq")"
[[ "$out" == "test menu" ]] || { echo "FAIL: launcher did not safely quote paths containing spaces: $out" >&2; exit 1; }

# Source symlinks are rejected rather than silently skipped by find -type f.
mkdir -p "$work/source-link"
printf '# linked payload\n' > "$work/source-link/payload.sh"
ln -s "$work/source-link/payload.sh" "$src/lib/linked.sh"
if ANQ_INSTALL_DIR="$work/another/anq" ANQ_BIN_DIR="$work/another/bin" bash "$src/install.sh" >/dev/null 2>&1; then
  echo "FAIL: installer accepted symlink in source lib" >&2; exit 1
fi

echo "PASS: installer deploys and updates in isolated paths, and rejects symlink destinations/launchers"
