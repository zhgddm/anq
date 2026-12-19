#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
source "$ROOT_DIR/lib/ssh_transaction.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
lock="$tmp/lock"
state="$tmp/state"
events="$tmp/events"
mockbin="$tmp/bin"
mkdir -p "$mockbin"
cat > "$mockbin/systemctl" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$ANQ_SYSTEMCTL_LOG"
case "$1" in stop) exit 0 ;; *) exit 1 ;; esac
MOCK
chmod +x "$mockbin/systemctl"
export ANQ_SYSTEMCTL_LOG="$tmp/systemctl.log"
rollback_ok() { echo rollback >> "$events"; }
rollback_fail() { echo rollback-failed >> "$events"; return 1; }

# Rollback wins the lock: confirmation must reject after rollback completes.
printf 'pending\n' > "$state"
: > "$events"
_anq_rollback_guarded "$lock" "$state" rollback_ok
[[ "$(cat "$state")" == rolled_back ]]
[[ "$(cat "$events")" == rollback ]]
if PATH="$mockbin:$PATH" _anq_confirm_guarded "$lock" "$state" anq-test; then
  echo "FAIL: confirmation accepted after rollback" >&2; exit 1
fi

# Confirmation wins the lock: a later queued rollback must become a no-op.
rm -f "$lock"
printf 'pending\n' > "$state"
: > "$events"
PATH="$mockbin:$PATH" _anq_confirm_guarded "$lock" "$state" anq-test
[[ "$(cat "$state")" == confirmed ]]
_anq_rollback_guarded "$lock" "$state" rollback_ok
[[ ! -s "$events" ]] || { echo "FAIL: rollback ran after confirmed state" >&2; exit 1; }
grep -q '^stop anq-test.timer$' "$ANQ_SYSTEMCTL_LOG"

# Failed rollback is recorded and cannot be falsely confirmed.
rm -f "$lock"
printf 'pending\n' > "$state"
if _anq_rollback_guarded "$lock" "$state" rollback_fail; then
  echo "FAIL: failed rollback reported success" >&2; exit 1
fi
[[ "$(cat "$state")" == rollback_failed ]]
if PATH="$mockbin:$PATH" _anq_confirm_guarded "$lock" "$state" anq-test; then
  echo "FAIL: confirmation accepted after rollback failure" >&2; exit 1
fi

echo "PASS: serialized state machine covers rollback-first, confirmation-first, and rollback failure"
echo "NOTE: systemd scheduling and the production SSH policy path are not tested."
