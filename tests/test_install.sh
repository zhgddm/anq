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


# A nested module directory symlink must be rejected before writing outside the install tree.
mkdir -p "$src/lib/plugins" "$work/opt/anq/lib"
printf '# nested module\n' > "$src/lib/plugins/nested.sh"
mkdir -p "$work/nested-external"
printf 'external sentinel\n' > "$work/nested-external/nested.sh"
ln -s "$work/nested-external" "$work/opt/anq/lib/plugins"
if ANQ_INSTALL_DIR="$work/opt/anq" ANQ_BIN_DIR="$work/usr/local/bin" bash "$src/install.sh" >/dev/null 2>&1; then
  echo "FAIL: installer accepted symlinked nested module directory" >&2; exit 1
fi
[[ "$(cat "$work/nested-external/nested.sh")" == "external sentinel" ]] || {
  echo "FAIL: installer modified file through nested module symlink" >&2; exit 1;
}
rm -f "$work/opt/anq/lib/plugins"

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
rm -f "$src/lib/linked.sh"


# Inject a publication failure after the menu was replaced; all prior files must be restored.
rollback_install="$work/rollback/opt/anq"
rollback_bin="$work/rollback/bin"
mock_bin="$work/rollback/mock-bin"
mkdir -p "$rollback_install/lib" "$rollback_bin" "$mock_bin"
printf 'old menu\n' > "$rollback_install/menu.sh"
printf 'old module\n' > "$rollback_install/lib/test.sh"
printf 'old launcher\n' > "$rollback_bin/anq"
cat > "$mock_bin/mv" <<'MOCK'
#!/usr/bin/env bash
count_file="$ANQ_MV_COUNT_FILE"
count=0
[[ -f "$count_file" ]] && read -r count < "$count_file"
count=$((count + 1))
printf '%s\n' "$count" > "$count_file"
if [[ "$count" == 2 && ! -e "$ANQ_MV_FAILED_FILE" ]]; then
  : > "$ANQ_MV_FAILED_FILE"
  exit 73
fi
exec /bin/mv "$@"
MOCK
chmod +x "$mock_bin/mv"
count_file="$work/rollback/mv-count"
failed_file="$work/rollback/mv-failed"
if PATH="$mock_bin:$PATH" ANQ_MV_COUNT_FILE="$count_file" ANQ_MV_FAILED_FILE="$failed_file" \
  ANQ_INSTALL_DIR="$rollback_install" ANQ_BIN_DIR="$rollback_bin" bash "$src/install.sh" >/dev/null 2>&1; then
  echo "FAIL: installer ignored injected publication failure" >&2; exit 1
fi
[[ "$(cat "$rollback_install/menu.sh")" == "old menu" ]] || { echo "FAIL: menu was not rolled back" >&2; exit 1; }
[[ "$(cat "$rollback_install/lib/test.sh")" == "old module" ]] || { echo "FAIL: module was not rolled back" >&2; exit 1; }
[[ "$(cat "$rollback_bin/anq")" == "old launcher" ]] || { echo "FAIL: launcher was not preserved" >&2; exit 1; }
if find "$rollback_install" -maxdepth 1 -name '.anq-install.*' -print -quit | grep -q .; then
  echo "FAIL: successful rollback left a transaction directory" >&2; exit 1
fi


# If a rollback rename also fails, keep the transaction snapshot for manual recovery.
failed_install="$work/rollback-failed/opt/anq"
failed_bin="$work/rollback-failed/bin"
failed_mock="$work/rollback-failed/mock-bin"
mkdir -p "$failed_install/lib" "$failed_bin" "$failed_mock"
printf 'preserve menu\n' > "$failed_install/menu.sh"
printf 'preserve module\n' > "$failed_install/lib/test.sh"
printf 'preserve launcher\n' > "$failed_bin/anq"
cat > "$failed_mock/mv" <<'MOCK'
#!/usr/bin/env bash
count=0
[[ -f "$ANQ_MV_COUNT_FILE" ]] && read -r count < "$ANQ_MV_COUNT_FILE"
count=$((count + 1))
printf '%s\n' "$count" > "$ANQ_MV_COUNT_FILE"
if [[ "$count" == 2 || "$count" == 5 ]]; then exit 74; fi
exec /bin/mv "$@"
MOCK
chmod +x "$failed_mock/mv"
failed_count="$work/rollback-failed/mv-count"
if PATH="$failed_mock:$PATH" ANQ_MV_COUNT_FILE="$failed_count" \
  ANQ_INSTALL_DIR="$failed_install" ANQ_BIN_DIR="$failed_bin" bash "$src/install.sh" >/dev/null 2>&1; then
  echo "FAIL: installer ignored injected rollback failure" >&2; exit 1
fi
txn_dir="$(find "$failed_install" -maxdepth 1 -type d -name '.anq-install.*' -print -quit)"
[[ -n "$txn_dir" && -f "$txn_dir/previous/0" ]] || {
  echo "FAIL: installer did not preserve snapshot after rollback failure" >&2; exit 1;
}
[[ "$(cat "$txn_dir/previous/0")" == "preserve menu" ]] || {
  echo "FAIL: preserved rollback snapshot has unexpected content" >&2; exit 1;
}


# A snapshot-copy failure must abort before publishing and clean its private transaction directory.
snapshot_install="$work/snapshot-failed/opt/anq"
snapshot_bin="$work/snapshot-failed/bin"
snapshot_mock="$work/snapshot-failed/mock-bin"
mkdir -p "$snapshot_install/lib" "$snapshot_bin" "$snapshot_mock"
printf 'snapshot old menu\n' > "$snapshot_install/menu.sh"
printf 'snapshot old module\n' > "$snapshot_install/lib/test.sh"
printf 'snapshot old launcher\n' > "$snapshot_bin/anq"
cat > "$snapshot_mock/cp" <<'MOCK'
#!/usr/bin/env bash
for arg in "$@"; do
  [[ "$arg" == */previous/* ]] && exit 75
done
exec /bin/cp "$@"
MOCK
chmod +x "$snapshot_mock/cp"
if PATH="$snapshot_mock:$PATH" ANQ_INSTALL_DIR="$snapshot_install" ANQ_BIN_DIR="$snapshot_bin" bash "$src/install.sh" >/dev/null 2>&1; then
  echo "FAIL: installer ignored snapshot-copy failure" >&2; exit 1
fi
[[ "$(cat "$snapshot_install/menu.sh")" == "snapshot old menu" && "$(cat "$snapshot_install/lib/test.sh")" == "snapshot old module" && "$(cat "$snapshot_bin/anq")" == "snapshot old launcher" ]] || {
  echo "FAIL: snapshot failure changed a live installation file" >&2; exit 1;
}
if find "$snapshot_install" -maxdepth 1 -name '.anq-install.*' -print -quit | grep -q .; then
  echo "FAIL: snapshot failure left a transaction directory" >&2; exit 1
fi


# The manifest owns only listed files; obsolete listed modules are removed on upgrade.
manifest_install="$work/manifest/opt/anq"
manifest_bin="$work/manifest/bin"
manifest_src="$work/manifest/source"
mkdir -p "$manifest_src/lib" "$manifest_install/lib" "$manifest_bin"
cp "$src/install.sh" "$manifest_src/install.sh"
printf '# menu\n' > "$manifest_src/menu.sh"
printf '# current module\n' > "$manifest_src/lib/current.sh"
printf '# obsolete module\n' > "$manifest_install/lib/obsolete.sh"
printf '# user-owned unknown file\n' > "$manifest_install/lib/keep-me.txt"
printf 'menu.sh\nlib/obsolete.sh\n' > "$manifest_install/.anq-manifest"
ANQ_INSTALL_DIR="$manifest_install" ANQ_BIN_DIR="$manifest_bin" bash "$manifest_src/install.sh" >/dev/null
[[ -f "$manifest_install/lib/current.sh" && ! -e "$manifest_install/lib/obsolete.sh" ]] || {
  echo "FAIL: upgrade did not reconcile manifest-owned obsolete module" >&2; exit 1;
}
[[ -f "$manifest_install/lib/keep-me.txt" ]] || {
  echo "FAIL: upgrade removed an unowned file" >&2; exit 1;
}
grep -Fxq 'lib/current.sh' "$manifest_install/.anq-manifest" || {
  echo "FAIL: manifest omitted current module" >&2; exit 1;
}
if grep -Fxq 'lib/obsolete.sh' "$manifest_install/.anq-manifest"; then
  echo "FAIL: manifest retained obsolete module" >&2; exit 1
fi

# A malformed manifest must fail closed without deleting or replacing existing files.
printf '../outside.sh\n' > "$manifest_install/.anq-manifest"
printf 'keep current\n' > "$manifest_install/lib/current.sh"
if ANQ_INSTALL_DIR="$manifest_install" ANQ_BIN_DIR="$manifest_bin" bash "$manifest_src/install.sh" >/dev/null 2>&1; then
  echo "FAIL: installer accepted path traversal in manifest" >&2; exit 1
fi
[[ "$(cat "$manifest_install/lib/current.sh")" == "keep current" ]] || {
  echo "FAIL: invalid manifest changed existing files" >&2; exit 1;
}
printf 'menu.sh\nmenu.sh\n' > "$manifest_install/.anq-manifest"
if ANQ_INSTALL_DIR="$manifest_install" ANQ_BIN_DIR="$manifest_bin" bash "$manifest_src/install.sh" >/dev/null 2>&1; then
  echo "FAIL: installer accepted duplicate manifest entries" >&2; exit 1
fi

# Legacy installations without a manifest must not guess ownership of stale files.
legacy_install="$work/legacy/opt/anq"
legacy_bin="$work/legacy/bin"
legacy_src="$work/legacy/source"
mkdir -p "$legacy_install/lib" "$legacy_bin" "$legacy_src/lib"
cp "$src/install.sh" "$legacy_src/install.sh"
printf "# menu\\n" > "$legacy_src/menu.sh"
printf "# current\\n" > "$legacy_src/lib/current.sh"
printf "legacy module\\n" > "$legacy_install/lib/legacy-old.sh"
ANQ_INSTALL_DIR="$legacy_install" ANQ_BIN_DIR="$legacy_bin" bash "$legacy_src/install.sh" >/dev/null
[[ -f "$legacy_install/lib/legacy-old.sh" ]] || { echo "FAIL: first upgrade removed untracked legacy file" >&2; exit 1; }
grep -Fxq "lib/current.sh" "$legacy_install/.anq-manifest" || { echo "FAIL: first upgrade did not create ownership manifest" >&2; exit 1; }
# If manifest publication fails after stale-file removal, rollback restores the old file and manifest.
stale_rb="$work/stale-rollback/opt/anq"
stale_bin="$work/stale-rollback/bin"
stale_src="$work/stale-rollback/source"
stale_mock="$work/stale-rollback/mock-bin"
mkdir -p "$stale_rb/lib" "$stale_bin" "$stale_src/lib" "$stale_mock"
cp "$src/install.sh" "$stale_src/install.sh"
printf "# new menu\n" > "$stale_src/menu.sh"
printf "# new module\n" > "$stale_src/lib/current.sh"
printf "old menu\n" > "$stale_rb/menu.sh"
printf "old module\n" > "$stale_rb/lib/current.sh"
printf "old obsolete\n" > "$stale_rb/lib/obsolete.sh"
printf "old launcher\n" > "$stale_bin/anq"
printf "menu.sh\nlib/current.sh\nlib/obsolete.sh\n" > "$stale_rb/.anq-manifest"
cat > "$stale_mock/mv" <<'MOCK'
#!/usr/bin/env bash
count=0
[[ -f "$ANQ_MV_COUNT_FILE" ]] && read -r count < "$ANQ_MV_COUNT_FILE"
count=$((count + 1))
printf "%s\n" "$count" > "$ANQ_MV_COUNT_FILE"
[[ "$count" != 4 ]] || exit 76
exec /bin/mv "$@"
MOCK
chmod +x "$stale_mock/mv"
if PATH="$stale_mock:$PATH" ANQ_MV_COUNT_FILE="$work/stale-rollback/count" ANQ_INSTALL_DIR="$stale_rb" ANQ_BIN_DIR="$stale_bin" bash "$stale_src/install.sh" >/dev/null 2>&1; then
  echo "FAIL: installer ignored manifest publication failure" >&2; exit 1
fi
[[ "$(cat "$stale_rb/lib/obsolete.sh")" == "old obsolete" ]] || { echo "FAIL: stale file was not restored after rollback" >&2; exit 1; }
grep -Fxq "lib/obsolete.sh" "$stale_rb/.anq-manifest" || { echo "FAIL: old manifest was not restored" >&2; exit 1; }
[[ "$(cat "$stale_rb/menu.sh")" == "old menu" && "$(cat "$stale_rb/lib/current.sh")" == "old module" && "$(cat "$stale_bin/anq")" == "old launcher" ]] || { echo "FAIL: rollback after stale cleanup did not restore old installation" >&2; exit 1; }
echo "PASS: installer deploys and updates in isolated paths, rejects symlinks, and rolls back failed publication"
