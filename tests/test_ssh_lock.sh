#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
source "$ROOT_DIR/lib/ssh_transaction.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
lock="$tmp/lock"
marker="$tmp/rolled-back"
events="$tmp/events"
: > "$events"
rollback_ok() { echo rollback >> "$events"; }
rollback_fail() { echo rollback-failed >> "$events"; return 1; }

_anq_rollback_guarded "$lock" "$marker" rollback_ok
[[ -e "$marker" ]] || { echo "FAIL: rollback completion marker missing" >&2; exit 1; }
[[ "$(cat "$events")" == rollback ]] || { echo "FAIL: rollback callback not run" >&2; exit 1; }

rm -f "$marker"
: > "$events"
if _anq_rollback_guarded "$lock" "$marker" rollback_fail; then
  echo "FAIL: failed rollback reported success" >&2; exit 1
fi
[[ ! -e "$marker" ]] || { echo "FAIL: failed rollback marked complete" >&2; exit 1; }

 : > "$events"
(
  exec 8>"$lock"
  flock -x 8
  _anq_rollback_guarded "$lock" "$marker" rollback_ok
  [[ ! -e "$marker" ]]
)
[[ ! -s "$events" ]] || { echo "FAIL: rollback ran while confirmation held lock" >&2; exit 1; }

_anq_rollback_guarded "$lock" "$marker" rollback_ok
[[ -e "$marker" ]] || { echo "FAIL: rollback marker not written" >&2; exit 1; }

echo "PASS: rollback/confirmation lock primitives serialize callbacks and preserve rollback state"
echo "NOTE: systemctl stop/is-active behavior and production SSH application remain untested."
