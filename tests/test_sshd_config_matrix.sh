#!/usr/bin/env bash
# Validate ANQ's candidate sshd_config against the real OpenSSH parser.
# Read-only with respect to /etc/ssh and all host services.
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/lib/ssh_auth.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

sshd_bin="$(_anq_sshd_bin)" || fail "sshd not found"
config=/etc/ssh/sshd_config
[[ -f "$config" && ! -L "$config" ]] || fail "sshd_config missing, symlinked, or non-regular"

work="$(mktemp -d)"
ANQ_TMP=""
ANQ_CANDIDATE=""
run_dir_created=0
if [[ ! -d /run/sshd ]]; then
  install -d -m 0755 /run/sshd || fail "cannot prepare OpenSSH runtime directory /run/sshd"
  run_dir_created=1
fi
cleanup() {
  [[ -z "$ANQ_TMP" ]] || rm -f -- "$ANQ_TMP"
  [[ -z "$ANQ_CANDIDATE" ]] || rm -f -- "$ANQ_CANDIDATE"
  rm -rf -- "$work"
  [[ "$run_dir_created" == 0 ]] || rmdir /run/sshd 2>/dev/null || true
}
trap cleanup EXIT

_anq_ssh_config_layout_supported /etc/ssh || fail "default distro SSH Include layout is outside ANQ's supported safe subset"
cp -p -- "$config" "$work/sshd_config"
ANQ_CFG="$work/sshd_config"
ANQ_SSHD_BIN="$sshd_bin"
_anq_prod_prepare || fail "ANQ candidate config failed real sshd -t validation"

effective() {
  local file="$1" user="$2"
  if [[ "$file" == default ]]; then
    "$sshd_bin" -T -C "user=$user,host=localhost,addr=127.0.0.1"
  else
    "$sshd_bin" -T -f "$file" -C "user=$user,host=localhost,addr=127.0.0.1"
  fi
}
value() {
  local config_text="$1" key="$2"
  awk -v key="$key" '$1==key {print $2; exit}' <<<"$config_text"
}

base_root="$(effective default root)" || fail "cannot read baseline root effective configuration"
new_root="$(effective "$ANQ_CANDIDATE" root)" || fail "cannot read candidate root effective configuration"
base_tunnel="$(effective default anq-compat)" || fail "cannot read baseline ordinary-user configuration"
new_tunnel="$(effective "$ANQ_CANDIDATE" anq-compat)" || fail "cannot read candidate ordinary-user configuration"

if [[ "$(value "$new_root" permitrootlogin)" != prohibit-password ]]; then
  printf 'DEBUG candidate=%s baseline=%s file=%s\\n' "$(value "$new_root" permitrootlogin)" "$(value "$base_root" permitrootlogin)" "$ANQ_CANDIDATE" >&2
  sed -n '1,18p' "$ANQ_CANDIDATE" >&2
  fail "candidate did not enforce PermitRootLogin prohibit-password"
fi
[[ "$(value "$new_root" pubkeyauthentication)" == "$(value "$base_root" pubkeyauthentication)" ]] ||
  fail "candidate unexpectedly changed root PubkeyAuthentication"
[[ "$(value "$new_root" authenticationmethods)" == "$(value "$base_root" authenticationmethods)" ]] ||
  fail "candidate unexpectedly changed root AuthenticationMethods"
[[ "$(value "$new_tunnel" passwordauthentication)" == "$(value "$base_tunnel" passwordauthentication)" ]] ||
  fail "candidate changed ordinary-user PasswordAuthentication"
[[ "$(value "$new_tunnel" authenticationmethods)" == "$(value "$base_tunnel" authenticationmethods)" ]] ||
  fail "candidate changed ordinary-user AuthenticationMethods"

printf 'Baseline ordinary-user passwordauthentication: %s\n' "$(value "$base_tunnel" passwordauthentication)"
printf 'Candidate root permitrootlogin: %s\n' "$(value "$new_root" permitrootlogin)"
pass "real OpenSSH parser accepts ANQ candidate; ordinary-user password policy and authentication methods are preserved"
echo "NOTE: no host sshd config, key, password, firewall rule, or service was modified."
