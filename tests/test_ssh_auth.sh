#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
LIB="$ROOT_DIR/lib/ssh_auth.sh"
TXN_LIB="$ROOT_DIR/lib/ssh_transaction.sh"
FW_LIB="$ROOT_DIR/lib/firewall_audit.sh"
F2B_LIB="$ROOT_DIR/lib/fail2ban_audit.sh"

bash -n "$ROOT_DIR/menu.sh"
bash -n "$LIB"
bash -n "$TXN_LIB"
bash -n "$FW_LIB"
bash -n "$F2B_LIB"
bash -n "$ROOT_DIR/tests/test_fail2ban_audit.sh"
bash -n "$ROOT_DIR/tests/test_firewall_audit.sh"
bash -n "$ROOT_DIR/tests/test_ssh_transaction.sh"
bash -n "$ROOT_DIR/tests/test_ssh_lock.sh"

source "$LIB"
source "$FW_LIB"
source "$F2B_LIB"
for fn in ssh_auth_audit ssh_auth_preview ssh_auth_status_detail \
          ssh_import_root_key ssh_apply_root_key_policy \
          _anq_firewall_status _anq_firewall_components _anq_iptables_has_filtering; do
  declare -F "$fn" >/dev/null || {
    echo "FAIL: missing function $fn" >&2
    exit 1
  }
done
for fn in _anq_fail2ban_overview _anq_fail2ban_jails _anq_fail2ban_config_audit; do
  declare -F "$fn" >/dev/null || { echo "FAIL: missing function $fn" >&2; exit 1; }
done

# Static safety invariants: this test never changes host configuration.
if grep -Eq '^[[:space:]]*PasswordAuthentication[[:space:]]+no([[:space:]]|$)' "$LIB"; then
  echo "FAIL: global PasswordAuthentication no found" >&2
  exit 1
fi
grep -Fq '[[ -L "$auth" || ( -e "$auth" && ! -f "$auth" ) ]]' "$LIB" || {
  echo "FAIL: authorized_keys symlink/non-regular-file rejection missing" >&2
  exit 1
}
grep -Fq 'mktemp "$sshdir/.authorized_keys.anq.XXXXXX"' "$LIB" || {
  echo "FAIL: key import must prepare a same-directory temporary file" >&2
  exit 1
}
grep -Fq 'mv -f -- "$new_auth" "$auth"' "$LIB" || {
  echo "FAIL: key import must atomically replace authorized_keys" >&2
  exit 1
}
grep -Fq '_anq_ssh_config_layout_supported /etc/ssh' "$LIB" || {
  echo "FAIL: recursive Include/Match layout validation missing" >&2
  exit 1
}
grep -Fq 'PermitRootLogin prohibit-password' "$LIB" || {
  echo "FAIL: root-only key policy directive missing" >&2
  exit 1
}
grep -Fq 'ANQ_TXN_ID="ssh-root-policy-$(date +%s%N)-$$"' "$LIB" || {
  echo "FAIL: rollback systemd unit name must end with a numeric shell PID, not a literal dollar sign" >&2
  exit 1
}
grep -Fq 'Include|Match' "$LIB" || {
  echo "FAIL: Include/Match fail-closed guard missing" >&2
  exit 1
}
grep -Fq 'systemd-run --quiet --unit="$ANQ_UNIT" --on-active=180s' "$LIB" || {
  echo "FAIL: transaction rollback timer setup missing" >&2
  exit 1
}
grep -Fq '_anq_rollback_guarded "$ANQ_LOCK" "$ANQ_STATE" _anq_prod_restore' "$LIB" || {
  echo "FAIL: immediate rollback is not protected by shared transaction lock" >&2
  exit 1
}
grep -Fq '_anq_confirm_guarded "$ANQ_LOCK" "$ANQ_STATE" "$ANQ_UNIT"' "$LIB" || {
  echo "FAIL: confirmation is not protected by shared transaction lock" >&2
  exit 1
}
grep -Fq '_anq_rollback_guarded "$ANQ_LOCK" "$ANQ_STATE" _anq_timer_restore' "$LIB" || {
  echo "FAIL: timer rollback is not protected by shared transaction lock" >&2
  exit 1
}
grep -Fq 'source "$ANQ_TXN_DIR/ssh_transaction.sh"' "$LIB" || {
  echo "FAIL: rollback transaction helper snapshot is missing" >&2
  exit 1
}
grep -Fq 'state="$(cat -- "$state_file")"' "$TXN_LIB" || {
  echo "FAIL: missing transaction state must not default to pending" >&2
  exit 1
}
grep -Fq 'retry_unit="$ANQ_UNIT-retry-\$(date +%s%N)-\$\$"' "$LIB" || {
  echo "FAIL: failed timer rollback retry is missing" >&2
  exit 1
}
grep -Fq 'tar -tzf "$ANQ_ARCHIVE" >/dev/null' "$LIB" || {
  echo "FAIL: rollback archive validation missing" >&2
  exit 1
}
grep -Fq '"$sshd_bin" -t' "$LIB" || {
  echo "FAIL: sshd syntax validation missing" >&2
  exit 1
}

test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT

# Exercise Include-layout validation against isolated Debian-style drop-ins.
ssh_fixture="$test_dir/ssh-layout"
mkdir -p "$ssh_fixture/sshd_config.d/nested"
printf 'Include %s/sshd_config.d/*.conf\n' "$ssh_fixture" > "$ssh_fixture/sshd_config"
printf 'PasswordAuthentication yes\n' > "$ssh_fixture/sshd_config.d/10-auth.conf"
printf 'Include nested/*.conf\n' >> "$ssh_fixture/sshd_config.d/10-auth.conf"
printf 'Match User client-only\nInclude /tmp/client-ssh-config.conf\n' > "$ssh_fixture/ssh_config"
printf 'PermitRootLogin yes\n' > "$ssh_fixture/sshd_config.d/nested/20-root.conf"
# Host-key symlinks are not sshd config inputs and must not cause a false rejection.
printf 'fixture host key\n' > "$ssh_fixture/host-key-source"
ln -s "$ssh_fixture/host-key-source" "$ssh_fixture/ssh_host_ed25519_key"
_anq_ssh_config_layout_supported "$ssh_fixture" || {
  echo "FAIL: safe in-tree Include layout was rejected" >&2
  exit 1
}
printf 'Match User testuser\n  PasswordAuthentication no\n' >> "$ssh_fixture/sshd_config.d/10-auth.conf"
if _anq_ssh_config_layout_supported "$ssh_fixture"; then
  echo "FAIL: Match directive in included drop-in was accepted" >&2
  exit 1
fi
printf 'PasswordAuthentication yes\n' > "$ssh_fixture/sshd_config.d/10-auth.conf"
printf 'Include /tmp/external-ssh.conf\n' >> "$ssh_fixture/sshd_config"
if _anq_ssh_config_layout_supported "$ssh_fixture"; then
  echo "FAIL: Include escaping the SSH config tree was accepted" >&2
  exit 1
fi
printf 'Include %s/sshd_config.d/*.conf\n' "$ssh_fixture" > "$ssh_fixture/sshd_config"
ln -s "$ssh_fixture/sshd_config.d/10-auth.conf" "$ssh_fixture/sshd_config.d/linked.conf"
if _anq_ssh_config_layout_supported "$ssh_fixture"; then
  echo "FAIL: symlink inside SSH config tree was accepted" >&2
  exit 1
fi
echo "PASS: safe in-tree Include accepted; Match, external Include and symlink layouts rejected"

# Default ACCEPT policies alone must not be reported as active packet filtering.
mock_iptables="$test_dir/mock-iptables"
cat > "$mock_iptables" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '-P INPUT ACCEPT' '-P FORWARD ACCEPT' '-P OUTPUT ACCEPT'
SH
chmod +x "$mock_iptables"
if _anq_iptables_has_filtering "$mock_iptables"; then
  echo "FAIL: default ACCEPT policies were misclassified as filtering" >&2
  exit 1
fi
cat > "$mock_iptables" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '-P INPUT DROP' '-P FORWARD ACCEPT' '-P OUTPUT ACCEPT'
SH
if ! _anq_iptables_has_filtering "$mock_iptables"; then
  echo "FAIL: DROP default policy was not detected" >&2
  exit 1
fi
cat > "$mock_iptables" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '-P INPUT ACCEPT' '-A INPUT -s 192.0.2.0/24 -j DROP'
SH
if ! _anq_iptables_has_filtering "$mock_iptables"; then
  echo "FAIL: explicit filtering rule was not detected" >&2
  exit 1
fi
echo "PASS: iptables detector ignores default ACCEPT but detects DROP and explicit rules"

# Exercise atomic replacement only inside the same disposable temporary directory.
printf 'original\n' > "$test_dir/sshd_config"
chmod 0640 "$test_dir/sshd_config"
printf 'replacement\n' > "$test_dir/replacement"
_anq_atomic_replace "$test_dir/sshd_config" "$test_dir/replacement"
[[ "$(cat "$test_dir/sshd_config")" == "replacement" ]] || {
  echo "FAIL: atomic replacement did not install expected content" >&2
  exit 1
}
[[ "$(stat -c '%a' "$test_dir/sshd_config")" == "640" ]] || {
  echo "FAIL: atomic replacement did not preserve file mode" >&2
  exit 1
}
printf 'preserve-me\n' > "$test_dir/sshd_config"
if _anq_atomic_replace "$test_dir/sshd_config" "$test_dir/missing-source"; then
  echo "FAIL: atomic replacement accepted a missing source" >&2
  exit 1
fi
[[ "$(cat "$test_dir/sshd_config")" == "preserve-me" ]] || {
  echo "FAIL: failed replacement modified the original file" >&2
  exit 1
}
ln -s "$test_dir/sshd_config" "$test_dir/sshd_config.link"
if _anq_atomic_replace "$test_dir/sshd_config.link" "$test_dir/replacement"; then
  echo "FAIL: atomic replacement accepted a symlink target" >&2
  exit 1
fi
[[ -L "$test_dir/sshd_config.link" && "$(cat "$test_dir/sshd_config")" == "preserve-me" ]] || {
  echo "FAIL: symlink rejection changed the target" >&2
  exit 1
}
# Production transaction callbacks must have exactly one definition; Bash otherwise silently overrides earlier bodies.
for fn in _anq_prod_backup _anq_prod_schedule _anq_prod_prepare _anq_prod_install _anq_prod_validate _anq_prod_reload _anq_prod_restore _anq_prod_rollback _anq_prod_cancel _anq_prod_confirm; do
  count="$(grep -Fc "${fn}() {" "$LIB" || true)"
  [[ "$count" == 1 ]] || {
    echo "FAIL: expected exactly one definition of $fn, found ${count:-0}" >&2
    exit 1
  }
done

# Candidate syntax validation must happen before the live config is replaced.
candidate_line="$(grep -nF '"$ANQ_SSHD_BIN" -t -f "$ANQ_CANDIDATE"' "$LIB" | cut -d: -f1)"
replace_line="$(grep -nF '_anq_atomic_replace "$ANQ_CFG" "$ANQ_CANDIDATE"' "$LIB" | cut -d: -f1)"
[[ -n "$candidate_line" && -n "$replace_line" && "$candidate_line" -lt "$replace_line" ]] || {
  echo "FAIL: candidate sshd -t validation is not before atomic replacement" >&2
  exit 1
}

# Integration-test safety: never mutate the host root password.
if grep -Eq 'root_hash_saved|root_password_changed|usermod[[:space:]]+-p|chpasswd.*root|root_password=' "$ROOT_DIR/tests/integration_debian_ubuntu.sh"; then
  echo "FAIL: integration test must not change or restore the host root password" >&2
  exit 1
fi
grep -Fiq 'PermitRootLogin prohibit-password' "$ROOT_DIR/tests/integration_debian_ubuntu.sh" || {
  echo "FAIL: isolated sshd root policy assertion missing" >&2
  exit 1
}

echo "PASS: menu.sh and SSH library syntax"
echo "PASS: required SSH/firewall functions loaded"
echo "PASS: root-only key policy and Include/Match fail-closed guard"
echo "PASS: rollback timer guard and rollback-failure preservation"
echo "PASS: atomic config replacement, metadata preservation, symlink rejection, and failure safety"
echo "PASS: candidate sshd syntax validation precedes live config replacement"
echo "NOTE: static checks only; no host configuration is changed."
bash -n "$ROOT_DIR/tests/test_ssh_production_callbacks.sh"
bash "$ROOT_DIR/tests/test_ssh_production_callbacks.sh"
bash "$ROOT_DIR/tests/test_ssh_faults.sh"
bash "$ROOT_DIR/tests/test_firewall_audit.sh"
bash "$ROOT_DIR/tests/test_fail2ban_audit.sh"
bash "$ROOT_DIR/tests/test_ssh_transaction.sh"
bash "$ROOT_DIR/tests/test_ssh_lock.sh"
echo "NOTE: isolated systemd and loopback SSH integration tests still require a disposable Debian/Ubuntu VM."
