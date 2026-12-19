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

work="$(mktemp -d /tmp/anq-integration.XXXXXX)"
unit="anq-it-rollback-$$"
cleanup() {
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

echo
echo "LIMIT: this smoke test does not change or reload sshd, test remote authentication,"
echo "or prove ANQ's full failure/recovery paths. Those require a disposable VM snapshot"
echo "and separate SSH client sessions for root-key and ordinary-user password tests."
