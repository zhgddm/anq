#!/usr/bin/env bash
# ANQ isolated integration smoke test for Debian/Ubuntu.
# Run only inside a disposable test VM. It never edits /etc/ssh or reloads SSH.
set -Eeuo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

[[ "${EUID}" -eq 0 ]] || fail "run as root inside a disposable VM"
[[ -r /etc/os-release ]] || fail "cannot identify operating system"
. /etc/os-release
case "${ID:-}" in debian|ubuntu) ;; *) fail "supported OS is Debian/Ubuntu, found ${ID:-unknown}";; esac

for cmd in sshd systemctl systemd-run tar; do
  command -v "$cmd" >/dev/null 2>&1 || fail "missing required command: $cmd"
done
[[ "$(ps -p 1 -o comm= | tr -d ' ')" == systemd ]] || fail "PID 1 is not systemd; run in a systemd-enabled disposable VM"
systemctl is-system-running >/dev/null 2>&1 || {
  state="$(systemctl is-system-running 2>/dev/null || true)"
  [[ "$state" == degraded ]] || fail "systemd is not operational (state: ${state:-unknown})"
}

# Read-only validation of the host sshd configuration. No reload or restart.
sshd -t || fail "current sshd configuration is invalid"
sshd -T >/dev/null || fail "sshd cannot render effective configuration"
pass "host sshd config parses (read-only; no service reload)"

# The live-auth section intentionally changes a temporary test account and
# temporarily sets/restores root's password hash. Require an explicit disposable-VM opt-in.
[[ "${ANQ_DISPOSABLE_VM:-}" == YES ]] || fail "set ANQ_DISPOSABLE_VM=YES only inside a disposable test VM"
for cmd in ssh ssh-keygen sshpass useradd userdel chpasswd usermod python3; do
  command -v "$cmd" >/dev/null 2>&1 || fail "missing required command: $cmd"
done

work="$(mktemp -d /tmp/anq-integration.XXXXXX)"
unit="anq-it-rollback-$"
test_user="anqit_$"
sshd_pid=""
test_user_created=0
root_hash_saved="$(getent shadow root | cut -d: -f2)"
root_password_changed=0
cleanup() {
  if [[ -n "$sshd_pid" ]]; then kill "$sshd_pid" >/dev/null 2>&1 || true; wait "$sshd_pid" 2>/dev/null || true; fi
  if [[ "$root_password_changed" == 1 ]]; then
    if ! usermod -p "$root_hash_saved" root; then
      echo "WARNING: failed to restore original root password hash" >&2
    fi
  fi
  if [[ "$test_user_created" == 1 ]]; then userdel "$test_user" >/dev/null 2>&1 || true; fi
  systemctl stop "$unit.timer" "$unit.service" >/dev/null 2>&1 || true
  systemctl reset-failed "$unit.timer" "$unit.service" >/dev/null 2>&1 || true
  rm -rf -- "$work"
}
trap cleanup EXIT

# Verify archive creation, listing, and extraction against a disposable file.
mkdir -p "$work/source/etc/ssh" "$work/restore"
printf 'ANQ integration fixture\n' > "$work/source/etc/ssh/fixture.conf"
tar -czf "$work/backup.tar.gz" -C "$work/source" etc/ssh
tar -tzf "$work/backup.tar.gz" >/dev/null || fail "backup archive listing failed"
tar -xzf "$work/backup.tar.gz" -C "$work/restore"
cmp "$work/source/etc/ssh/fixture.conf" "$work/restore/etc/ssh/fixture.conf" || fail "archive restore mismatch"
pass "backup archive validation and restore"

# Exercise a real transient systemd timer; its action only creates a marker in /tmp.
marker="$work/rollback-fired"
cat > "$work/rollback-fixture.sh" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail
tar -tzf "$work/backup.tar.gz" >/dev/null
tar -xzf "$work/backup.tar.gz" -C "$work/restore"
touch "$marker"
EOF
chmod 0700 "$work/rollback-fixture.sh"
systemd-run --quiet --unit="$unit" --on-active=5s /bin/bash "$work/rollback-fixture.sh" ||
  fail "systemd-run could not schedule transient rollback timer"

deadline=$((SECONDS + 20))
while [[ ! -e "$marker" && "$SECONDS" -lt "$deadline" ]]; do sleep 1; done
[[ -e "$marker" ]] || {
  systemctl status "$unit.timer" "$unit.service" --no-pager || true
  fail "transient timer did not execute within 20 seconds"
}
pass "real systemd transient timer executed rollback fixture"

# Confirm the fixture's restore result after timer execution.
cmp "$work/source/etc/ssh/fixture.conf" "$work/restore/etc/ssh/fixture.conf" ||
  fail "timer rollback fixture did not restore expected data"
pass "timer-triggered rollback fixture restored expected data"

# Start a separate loopback-only sshd instance with a temporary config.
# The VM's normal SSH daemon and /etc/ssh files are never modified.
mkdir -p "$work/authorized_keys"
ssh-keygen -q -t ed25519 -N '' -f "$work/client_key"
ssh-keygen -q -t ed25519 -N '' -f "$work/host_key"
install -m 0600 "$work/client_key.pub" "$work/authorized_keys/root"
useradd --no-create-home --shell /bin/sh "$test_user"
test_user_created=1
user_password="ANQ-test-user-$(cat /proc/sys/kernel/random/uuid)"
root_password="ANQ-test-root-$(cat /proc/sys/kernel/random/uuid)"
printf '%s:%s\n' "$test_user" "$user_password" | chpasswd
root_password_changed=1
printf '%s:%s\n' root "$root_password" | chpasswd
install -o "$test_user" -g "$test_user" -m 0600 "$work/client_key.pub" "$work/authorized_keys/$test_user"

port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
cat > "$work/sshd_config" <<EOF
Port $port
ListenAddress 127.0.0.1
HostKey $work/host_key
PidFile $work/sshd.pid
AuthorizedKeysFile $work/authorized_keys/%u
PubkeyAuthentication yes
PasswordAuthentication yes
KbdInteractiveAuthentication no
UsePAM no
PermitRootLogin prohibit-password
PermitEmptyPasswords no
StrictModes yes
AllowUsers root $test_user
LogLevel VERBOSE
EOF
sshd -t -f "$work/sshd_config" || fail "isolated sshd test config failed syntax validation"
effective="$(sshd -T -f "$work/sshd_config" -C user=root,host=localhost,addr=127.0.0.1)"
grep -qx 'permitrootlogin prohibit-password' <<<"$effective" || fail "root policy is not prohibit-password"
grep -qx 'passwordauthentication yes' <<<"$effective" || fail "global password auth was not retained"
user_effective="$(sshd -T -f "$work/sshd_config" -C "user=$test_user,host=localhost,addr=127.0.0.1")"
grep -qx 'passwordauthentication yes' <<<"$user_effective" || fail "ordinary account password auth is not yes"
pass "isolated sshd effective policy: root key-only, ordinary password auth retained"

mkdir -p /run/sshd
sshd -D -e -f "$work/sshd_config" >"$work/sshd.log" 2>&1 &
sshd_pid=$!
ready=0
for _ in $(seq 1 10); do
  if ssh -o BatchMode=yes -o ConnectTimeout=1 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -p "$port" -i "$work/client_key" -o IdentitiesOnly=yes root@127.0.0.1 true >/dev/null 2>&1; then ready=1; break; fi
  kill -0 "$sshd_pid" 2>/dev/null || { cat "$work/sshd.log" >&2; fail "isolated sshd exited"; }
  sleep 1
done
[[ "$ready" == 1 ]] || { cat "$work/sshd.log" >&2; fail "isolated sshd did not accept root key"; }
pass "root public-key login succeeded against isolated sshd"

ssh_common=(-o ConnectTimeout=3 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -p "$port")
if sshpass -p "$root_password" ssh "${ssh_common[@]}" -o PreferredAuthentications=password -o PubkeyAuthentication=no root@127.0.0.1 true >/dev/null 2>&1; then
  fail "root password login unexpectedly succeeded"
fi
pass "root password login was rejected"

user_result="$(sshpass -p "$user_password" ssh "${ssh_common[@]}" -o PreferredAuthentications=password -o PubkeyAuthentication=no "$test_user"@127.0.0.1 'printf PASSWORD_AUTH_OK' 2>"$work/user-ssh.err")" ||
  { cat "$work/user-ssh.err" >&2; cat "$work/sshd.log" >&2; fail "ordinary account password login failed"; }
[[ "$user_result" == PASSWORD_AUTH_OK ]] || fail "ordinary account returned unexpected output"
pass "ordinary test account password login succeeded"

echo
echo "LIMIT: this validates a separate loopback sshd instance, not ANQ's live policy-apply"
echo "and rollback branches. The host sshd config and service were not changed/reloaded."
