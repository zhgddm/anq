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
[[ "${ANQ_DISPOSABLE_VM:-}" == YES ]] || fail "set ANQ_DISPOSABLE_VM=YES only inside a disposable test VM"

# OpenSSH requires this runtime directory even for sshd -t on minimal VMs.
install -d -m 0755 /run/sshd || fail "cannot prepare /run/sshd"

for cmd in sshd systemctl systemd-run tar; do
  command -v "$cmd" >/dev/null 2>&1 || fail "missing required command: $cmd"
done

sshd_bin="$(command -v sshd)"
[[ "$sshd_bin" == /* ]] || fail "sshd path is not absolute: $sshd_bin"
[[ "$(ps -p 1 -o comm= | tr -d ' ')" == systemd ]] || fail "PID 1 is not systemd; run in a systemd-enabled disposable VM"
state="$(systemctl is-system-running 2>/dev/null || true)"
deadline=$((SECONDS + 60))
while [[ "$state" == starting && "$SECONDS" -lt "$deadline" ]]; do
  sleep 2
  state="$(systemctl is-system-running 2>/dev/null || true)"
done
case "$state" in
  running|degraded|starting) ;;
  *) fail "systemd manager unavailable (state: ${state:-unknown})" ;;
esac

# Read-only validation of the host sshd configuration. No reload or restart.
sshd -t || fail "current sshd configuration is invalid"
sshd -T >/dev/null || fail "sshd cannot render effective configuration"
pass "host sshd config parses (read-only; no service reload)"

# The live-auth section creates a temporary account and loopback-only sshd.
# It never changes the host root password, host sshd config, or host SSH service.
for cmd in ssh ssh-keygen sshpass useradd userdel chpasswd python3 timeout; do
  command -v "$cmd" >/dev/null 2>&1 || fail "missing required command: $cmd"
done

work="$(mktemp -d /run/anq-integration.XXXXXX)"
unit="anq-it-rollback-${BASHPID}"
test_user="anqit_${BASHPID}"
root_test_user="anqroot_${BASHPID}"
sshd_pid=""
test_user_created=0
root_test_user_created=0
cleanup() {
  if [[ -n "$sshd_pid" ]]; then kill "$sshd_pid" >/dev/null 2>&1 || true; wait "$sshd_pid" 2>/dev/null || true; fi
  if [[ "$test_user_created" == 1 ]]; then userdel -r "$test_user" >/dev/null 2>&1 || true; fi
  if [[ "$root_test_user_created" == 1 ]]; then userdel "$root_test_user" >/dev/null 2>&1 || true; fi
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
install -o root -g root -m 0600 "$work/client_key.pub" "$work/authorized_keys/$root_test_user"
useradd --create-home --shell /bin/sh "$test_user"
test_user_created=1
useradd --non-unique --uid 0 --gid 0 --no-create-home --home-dir /root --shell /bin/sh "$root_test_user"
root_test_user_created=1
root_test_password="$(cat /proc/sys/kernel/random/uuid)"
printf '%s:%s\n' "$root_test_user" "$root_test_password" | chpasswd
user_password="ANQ-test-user-$(cat /proc/sys/kernel/random/uuid)"
printf '%s:%s\n' "$test_user" "$user_password" | chpasswd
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
AllowUsers root $root_test_user $test_user
LogLevel VERBOSE
EOF
sshd -t -f "$work/sshd_config" || fail "isolated sshd test config failed syntax validation"
effective="$(sshd -T -f "$work/sshd_config" -C user=root,host=localhost,addr=127.0.0.1)"
root_policy="$(awk '$1=="permitrootlogin" {print $2; exit}' <<<"$effective")"
[[ "$root_policy" == prohibit-password || "$root_policy" == without-password ]] ||
  fail "root policy is not key-only (sshd -T reported: ${root_policy:-missing})"
grep -qx 'passwordauthentication yes' <<<"$effective" || fail "global password auth was not retained"
user_effective="$(sshd -T -f "$work/sshd_config" -C "user=$test_user,host=localhost,addr=127.0.0.1")"
grep -qx 'passwordauthentication yes' <<<"$user_effective" || fail "ordinary account password auth is not yes"
pass "isolated sshd policy: root password methods prohibited; ordinary password auth retained"

mkdir -p /run/sshd
"$sshd_bin" -D -e -f "$work/sshd_config" >"$work/sshd.log" 2>&1 &
sshd_pid=$!
ready=0
for _ in $(seq 1 10); do
  if timeout 4s ssh -o BatchMode=yes -o ConnectTimeout=1 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -p "$port" -i "$work/client_key" -o IdentitiesOnly=yes "$root_test_user"@127.0.0.1 true >/dev/null 2>&1; then ready=1; break; fi
  kill -0 "$sshd_pid" 2>/dev/null || { cat "$work/sshd.log" >&2; fail "isolated sshd exited"; }
  sleep 1
done
[[ "$ready" == 1 ]] || { cat "$work/sshd.log" >&2; fail "isolated sshd did not accept root key"; }
pass "UID 0 test account public-key login succeeded against isolated sshd"

ssh_common=(-o ConnectTimeout=3 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -p "$port")
# Root password rejection is asserted from OpenSSH effective policy; the host root password is never changed.
if timeout 10s sshpass -p "$root_test_password" ssh "${ssh_common[@]}" -o PreferredAuthentications=password -o PubkeyAuthentication=no "$root_test_user"@127.0.0.1 true >/dev/null 2>&1; then
  fail "UID 0 test account password login unexpectedly succeeded"
fi
pass "UID 0 test account password login was rejected"

user_result="$(timeout 10s sshpass -p "$user_password" ssh "${ssh_common[@]}" -o PreferredAuthentications=password -o PubkeyAuthentication=no "$test_user"@127.0.0.1 'printf PASSWORD_AUTH_OK' 2>"$work/user-ssh.err")" ||
  { cat "$work/user-ssh.err" >&2; cat "$work/sshd.log" >&2; fail "ordinary account password login failed"; }
[[ "$user_result" == PASSWORD_AUTH_OK ]] || fail "ordinary account returned unexpected output"
pass "ordinary test account password login succeeded"

echo
echo "UID 0 policy is tested with a temporary UID 0 alias account; the host root password is never changed."
echo "This does not test ANQ live policy-apply branches. Host root password, sshd config, and SSH service are untouched."
