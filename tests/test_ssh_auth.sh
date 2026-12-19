#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"

bash -n "$ROOT_DIR/menu.sh"
bash -n "$ROOT_DIR/lib/ssh_auth.sh"

source "$ROOT_DIR/lib/ssh_auth.sh"
for fn in ssh_auth_audit ssh_auth_preview ssh_auth_status_detail \
          ssh_import_root_key ssh_apply_root_key_policy \
          _anq_firewall_status _anq_firewall_components; do
  declare -F "$fn" >/dev/null || {
    echo "FAIL: missing function $fn" >&2
    exit 1
  }
done

echo "PASS: menu.sh and lib/ssh_auth.sh syntax"
echo "PASS: SSH audit, key import, guarded policy and firewall status functions loaded"
echo "NOTE: no host configuration is changed by this test."
echo "NOTE: actual sshd/systemd behavior and remote login tests require Debian/Ubuntu test hosts."
