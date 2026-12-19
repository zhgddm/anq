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
: > "$ANQ_SYSTEMCTL_STARTED"
sleep 0.25
case "$1" in stop) exit 0 ;; *) exit 1 ;; esac
MOCK
chmod +x "$mockbin/systemctl"
export ANQ_SYSTEMCTL_LOG="$tmp/systemctl.log"
export ANQ_SYSTEMCTL_STARTED="$tmp/systemctl.started"
rollback_ok() { echo rollback >> "$events"; }
rollback_slow() { : > "$tmp/rollback.started"; sleep 0.25; echo rollback >> "$events"; }
rollback_fail() { echo rollback-failed >> "$events"; return 1; }
wait_for_file() {
  local f="$1" i
  for ((i=0;i<100;i++)); do [[ -e "$f" ]] && return 0; sleep 0.02; done
  echo "FAIL: timed out waiting for $f" >&2; exit 1
}

# Rollback gets the lock first. Confirmation waits, then rejects rolled_back.
printf 'pending\n' > "$state"
: > "$events"
rm -f "$tmp/rollback.started"
_anq_rollback_guarded "$lock" "$state" rollback_slow &
rb_pid=$!
wait_for_file "$tmp/rollback.started"
PATH="$mockbin:$PATH" _anq_confirm_guarded "$lock" "$state" anq-test &
confirm_pid=$!
wait "$rb_pid"
if wait "$confirm_pid"; then
  echo "FAIL: confirmation accepted after rollback won the lock" >&2; exit 1
fi
[[ "$(cat "$state")" == rolled_back ]]
[[ "$(cat "$events")" == rollback ]]

# Confirmation gets the lock first. While its systemctl callback is delayed,
# start the rollback service; it must wait, then observe confirmed and no-op.
rm -f "$lock" "$ANQ_SYSTEMCTL_STARTED"
printf 'pending\n' > "$state"
: > "$events"
PATH="$mockbin:$PATH" _anq_confirm_guarded "$lock" "$state" anq-test &
confirm_pid=$!
wait_for_file "$ANQ_SYSTEMCTL_STARTED"
_anq_rollback_guarded "$lock" "$state" rollback_ok &
rb_pid=$!
wait "$confirm_pid"
wait "$rb_pid"
[[ "$(cat "$state")" == confirmed ]]
[[ ! -s "$events" ]] || { echo "FAIL: rollback ran after confirmation won the lock" >&2; exit 1; }

# Failed rollback is recorded and cannot be falsely confirmed.
rm -f "$lock" "$ANQ_SYSTEMCTL_STARTED"
printf 'pending\n' > "$state"
if _anq_rollback_guarded "$lock" "$state" rollback_fail; then
  echo "FAIL: failed rollback reported success" >&2; exit 1
fi
[[ "$(cat "$state")" == rollback_failed ]]
if PATH="$mockbin:$PATH" _anq_confirm_guarded "$lock" "$state" anq-test; then
  echo "FAIL: confirmation accepted after rollback failure" >&2; exit 1
fi

# Pre-install abort marks the transaction terminal before stopping the timer.
rm -f "$lock" "$ANQ_SYSTEMCTL_STARTED"
printf 'pending\n' > "$state"
: > "$events"
PATH="$mockbin:$PATH" _anq_cancel_guarded "$lock" "$state" anq-test
[[ "$(cat "$state")" == aborted ]]
_anq_rollback_guarded "$lock" "$state" rollback_ok
[[ ! -s "$events" ]] || { echo "FAIL: rollback ran after aborted state" >&2; exit 1; }

# Missing transaction state must fail closed instead of silently becoming pending.
rm -f "$tmp/missing-state" "$tmp/missing-lock"
: > "$events"
if _anq_rollback_guarded "$tmp/missing-lock" "$tmp/missing-state" rollback_ok; then
  echo "FAIL: rollback accepted a missing state file" >&2; exit 1
fi
if PATH="$mockbin:$PATH" _anq_confirm_guarded "$tmp/missing-lock" "$tmp/missing-state" anq-test; then
  echo "FAIL: confirmation accepted a missing state file" >&2; exit 1
fi
[[ ! -e "$tmp/missing-state" && ! -s "$events" ]] || {
  echo "FAIL: missing state was created or rollback callback ran" >&2; exit 1;
}

echo "PASS: concurrent lock races, rollback failure, and safe abort state"
echo "NOTE: systemd scheduling and production SSH policy application remain untested."
