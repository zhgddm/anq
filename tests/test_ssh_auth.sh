#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
LIB="$ROOT_DIR/lib/ssh_auth.sh"

bash -n "$ROOT_DIR/menu.sh"
bash -n "$LIB"

source "$LIB"
for fn in ssh_auth_audit ssh_auth_preview ssh_auth_status_detail \
          ssh_import_root_key ssh_apply_root_key_policy \
          _anq_firewall_status _anq_firewall_components; do
  declare -F "$fn" >/dev/null || {
    echo "FAIL: missing function $fn" >&2
    exit 1
  }
done

# Static safety invariants: this test never changes host configuration.
if grep -Eq '^[[:space:]]*PasswordAuthentication[[:space:]]+no([[:space:]]|$)' "$LIB"; then
  echo "FAIL: global PasswordAuthentication no found" >&2
  exit 1
fi
grep -Fq 'PermitRootLogin prohibit-password' "$LIB" || {
  echo "FAIL: root-only key policy directive missing" >&2
  exit 1
}
grep -Fq 'Include|Match' "$LIB" || {
  echo "FAIL: Include/Match fail-closed guard missing" >&2
  exit 1
}
grep -Fq 'if ! systemd-run --quiet --unit="$unit" --on-active=180s' "$LIB" || {
  echo "FAIL: guarded rollback timer setup missing" >&2
  exit 1
}
grep -Fq 'if "$rollback_script"; then' "$LIB" || {
  echo "FAIL: rollback success must be checked before cancelling timer" >&2
  exit 1
}
grep -Fq '保留 180 秒自动回滚计时器' "$LIB" || {
  echo "FAIL: rollback failure must preserve timer" >&2
  exit 1
}
grep -Fq 'tar -tzf "$archive" >/dev/null' "$LIB" || {
  echo "FAIL: rollback archive validation missing" >&2
  exit 1
}
grep -Fq '"$sshd_bin" -t' "$LIB" || {
  echo "FAIL: sshd syntax validation missing" >&2
  exit 1
}

echo "PASS: menu.sh and lib/ssh_auth.sh syntax"
echo "PASS: required SSH/firewall functions loaded"
echo "PASS: no global PasswordAuthentication no directive"
echo "PASS: root-only key policy and Include/Match fail-closed guard"
echo "PASS: rollback timer guard and rollback-failure preservation"
echo "NOTE: static checks only; no host configuration is changed."
echo "NOTE: systemd timer behavior and remote authentication still require isolated Debian/Ubuntu integration tests."
