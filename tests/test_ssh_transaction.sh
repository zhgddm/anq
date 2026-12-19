#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
source "$ROOT_DIR/lib/ssh_transaction.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
log="$tmp/events"
: > "$log"
fail_at=""
record() { printf '%s\n' "$1" >> "$log"; }
phase() {
  local name="$1"
  record "$name"
  [[ " $fail_at " != *" $name "* ]]
}
cb_backup() { phase backup; }
cb_schedule() { phase schedule; }
cb_prepare() { phase prepare; }
cb_install() { phase install; }
cb_validate() { phase validate; }
cb_reload() { phase reload; }
cb_rollback() { phase rollback; }
cb_cancel() { phase cancel; }
cb_confirm() { phase confirm; }

expect_failure() {
  local expected="$1"
  if _anq_policy_transaction cb_backup cb_schedule cb_prepare cb_install cb_validate cb_reload cb_rollback cb_cancel cb_confirm; then
    echo "FAIL: expected transaction failure at $expected" >&2; exit 1
  fi
}
reset_case() { : > "$log"; fail_at="$1"; }

reset_case backup
expect_failure backup
[[ "$(cat "$log")" == backup ]] || { echo "FAIL: backup failure side effects" >&2; exit 1; }

reset_case schedule
expect_failure schedule
[[ "$(cat "$log")" == $'backup\nschedule' ]] || { echo "FAIL: schedule failure side effects" >&2; exit 1; }

reset_case prepare
expect_failure prepare
[[ "$(cat "$log")" == $'backup\nschedule\nprepare\ncancel' ]] || { echo "FAIL: prepare failure cleanup" >&2; exit 1; }

reset_case install
expect_failure install
[[ "$(cat "$log")" == $'backup\nschedule\nprepare\ninstall\ncancel' ]] || { echo "FAIL: install failure cleanup" >&2; exit 1; }

reset_case validate
expect_failure validate
[[ "$(cat "$log")" == $'backup\nschedule\nprepare\ninstall\nvalidate\nrollback\ncancel' ]] || { echo "FAIL: validation failure rollback order" >&2; exit 1; }

reset_case reload
expect_failure reload
[[ "$(cat "$log")" == $'backup\nschedule\nprepare\ninstall\nvalidate\nreload\nrollback\ncancel' ]] || { echo "FAIL: reload failure rollback order" >&2; exit 1; }

reset_case "validate rollback"
expect_failure validate
[[ "$(cat "$log")" == $'backup\nschedule\nprepare\ninstall\nvalidate\nrollback' ]] || { echo "FAIL: rollback failure must retain timer" >&2; exit 1; }

reset_case confirm
expect_failure confirm
[[ "$(cat "$log")" == $'backup\nschedule\nprepare\ninstall\nvalidate\nreload\nconfirm' ]] || { echo "FAIL: failed confirmation must retain timer" >&2; exit 1; }

reset_case ""
_anq_policy_transaction cb_backup cb_schedule cb_prepare cb_install cb_validate cb_reload cb_rollback cb_cancel cb_confirm
[[ "$(cat "$log")" == $'backup\nschedule\nprepare\ninstall\nvalidate\nreload\nconfirm' ]] || { echo "FAIL: successful transaction order" >&2; exit 1; }

echo "PASS: transaction fault injection covers backup, timer, prepare, install, validate, reload, rollback, and confirmation"
echo "NOTE: callbacks are test doubles; this does not execute or validate the production SSH policy application."
