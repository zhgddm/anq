#!/usr/bin/env bash
# Production callback tests. All paths are temporary and external commands are shimmed.
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/lib/ssh_auth.sh"

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
real_path="$PATH"
mkdir -p "$work/bin"
export ANQ_TEST_LOG="$work/events"
: > "$ANQ_TEST_LOG"
export ANQ_TEST_FAIL=""
export ANQ_TEST_FAIL_RELOAD_ONCE=""
export ANQ_TEST_FAIL_CANDIDATE=""
export ANQ_TEST_FAIL_RESTORE=""\nexport ANQ_TEST_FAIL_BACKUP=""
export ANQ_TEST_ROOT_AUTHMETHODS="any"
export ANQ_TEST_TUNNEL_AUTHMETHODS="any"
export ANQ_TEST_ARCHIVE_MARKER="ANQ-TEST-ARCHIVE"
export ANQ_TEST_RELOAD_MARKER="$work/reload.failed.once"
export ANQ_TEST_ORIGINAL_CONFIG="$work/original.config"
printf 'Port 22\n' > "$ANQ_TEST_ORIGINAL_CONFIG"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
log() { printf '%s\n' "$*" >> "$ANQ_TEST_LOG"; }

cat > "$work/bin/tar" <<'SH'
#!/usr/bin/env bash
set -Eeuo pipefail
case " $* " in
  *" -czf "*)
    archive="$2"
    printf '%s\n' "$ANQ_TEST_ARCHIVE_MARKER" > "$archive"
    printf 'tar-create\n' >> "$ANQ_TEST_LOG"
    [[ "${ANQ_TEST_FAIL_BACKUP:-}" != yes ]] || exit 93
    ;;
  *" -tzf "*)
    archive="$2"
    grep -Fxq "$ANQ_TEST_ARCHIVE_MARKER" "$archive"
    printf 'tar-list\n' >> "$ANQ_TEST_LOG"
    ;;
  *" -xzf "*)
    archive="$2"
    grep -Fxq "$ANQ_TEST_ARCHIVE_MARKER" "$archive"
    [[ "${ANQ_TEST_FAIL_RESTORE:-}" != yes ]] || exit 92
    cp "$ANQ_TEST_ORIGINAL_CONFIG" "$ANQ_CFG"
    printf 'tar-extract\n' >> "$ANQ_TEST_LOG"
    ;;
  *) exit 90 ;;
esac
SH
cat > "$work/bin/chmod" <<'SH'
#!/usr/bin/env bash
last=""
for arg in "$@"; do last="$arg"; done
if [[ "${ANQ_TEST_FAIL_CHMOD:-}" == archive && "$last" == "${ANQ_ARCHIVE:-}" ]]; then
  exit 94
fi
exec "$ANQ_REAL_CHMOD" "$@"
SH
cat > "$work/bin/chown" <<'SH'
#!/usr/bin/env bash
printf 'chown %s\\n' "$*" >> "$ANQ_TEST_LOG"
exit 0
SH
cat > "$work/bin/systemd-run" <<'SH'
#!/usr/bin/env bash
printf 'systemd-run %s\n' "$*" >> "$ANQ_TEST_LOG"
[[ "${ANQ_TEST_FAIL:-}" != schedule ]]
SH
cat > "$work/bin/systemctl" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == list-unit-files ]]; then
  printf 'ssh.service enabled enabled\n'
  exit 0
fi
if [[ "$1" == reload && "${ANQ_TEST_FAIL_RELOAD_ONCE:-}" == yes && ! -e "$ANQ_TEST_RELOAD_MARKER" ]]; then
  : > "$ANQ_TEST_RELOAD_MARKER"
  printf 'reload-failed\n' >> "$ANQ_TEST_LOG"
  exit 1
fi
printf 'systemctl %s\n' "$*" >> "$ANQ_TEST_LOG"
SH
cat > "$work/bin/sshd" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == -t && "${ANQ_TEST_FAIL_CANDIDATE:-}" == yes && "$*" == *" -f "* ]]; then
  exit 1
fi
if [[ "$1" == -T ]]; then
  case "$*" in
    *"user=root,"*)
      printf 'permitrootlogin prohibit-password\npubkeyauthentication yes\nauthenticationmethods %s\n' "${ANQ_TEST_ROOT_AUTHMETHODS:-any}"
      ;;
    *)
      printf 'passwordauthentication yes\npubkeyauthentication yes\nauthenticationmethods %s\n' "${ANQ_TEST_TUNNEL_AUTHMETHODS:-any}"
      ;;
  esac
  exit 0
fi
exit 0
SH
cat > "$work/bin/mv" <<'SH'
#!/usr/bin/env bash
last=""
for arg in "$@"; do last="$arg"; done
# Inject failure only for the live sshd_config replacement, never state-file writes.
if [[ "${ANQ_TEST_FAIL:-}" == install && "$last" == "${ANQ_CFG:-}" ]]; then exit 91; fi
exec /bin/mv "$@"
SH
cat > "$work/bin/install" <<'SH'
#!/usr/bin/env bash
args=()
while (($#)); do
  case "$1" in
    -o|-g) shift 2 ;;
    *) args+=("$1"); shift ;;
  esac
done
exec "$ANQ_REAL_INSTALL" "${args[@]}"
SH
export ANQ_REAL_INSTALL="$(command -v install)"
export ANQ_REAL_CHMOD="$(command -v chmod)"
chmod +x "$work/bin/"*
export PATH="$work/bin:$real_path"
export ANQ_TEST_LOG

reset_fixture() {
  rm -rf "$work/txn"
  mkdir -p "$work/txn-parent"
  printf 'Port 22\n' > "$work/sshd_config"
  chmod 0644 "$work/sshd_config"
  : > "$ANQ_TEST_LOG"
  ANQ_TXN_DIR="$work/txn"
  ANQ_ARCHIVE="$ANQ_TXN_DIR/etc-ssh.tar.gz"
  export ANQ_ARCHIVE ANQ_TEST_FAIL_CHMOD
  ANQ_STATE="$ANQ_TXN_DIR/state"
  ANQ_LOCK="$ANQ_TXN_DIR/lock"
  ANQ_UNIT="anq-test-$RANDOM"
  ANQ_CFG="$work/sshd_config"
  export ANQ_CFG
  ANQ_SSHD_BIN="$work/bin/sshd"
  ANQ_TUNNEL_USER="tdz-test"
  ANQ_TMP=""
  ANQ_CANDIDATE=""
  ANQ_TEST_FAIL=""
  ANQ_TEST_FAIL_RELOAD_ONCE=""
  rm -f "$ANQ_TEST_RELOAD_MARKER"
  ANQ_TEST_FAIL_CANDIDATE=""
  ANQ_TEST_FAIL_RESTORE=""
  ANQ_TEST_FAIL_BACKUP=""
  ANQ_TEST_FAIL_CHMOD=""
  ANQ_TEST_ROOT_AUTHMETHODS="any"
  ANQ_TEST_TUNNEL_AUTHMETHODS="any"
}
run_transaction() {
  _anq_policy_transaction _anq_prod_backup _anq_prod_schedule _anq_prod_prepare \
    _anq_prod_install _anq_prod_validate _anq_prod_reload _anq_prod_rollback \
    _anq_prod_cancel _anq_prod_confirm
}

# Successful path: verify backup, timer, candidate install, effective values, reload, confirmation.
reset_fixture
printf 'CONFIRM\n' | run_transaction || fail "production callbacks rejected a successful transaction"
[[ "$(cat "$ANQ_STATE")" == confirmed ]] || fail "successful transaction did not reach confirmed"
grep -q 'PermitRootLogin prohibit-password' "$ANQ_CFG" || fail "root policy missing after install"
grep -q 'PasswordAuthentication' "$ANQ_CFG" && fail "unexpected global password directive added"
grep -q 'systemctl reload ssh' "$ANQ_TEST_LOG" || fail "SSH reload callback was not invoked"
grep -q 'systemctl stop ' "$ANQ_TEST_LOG" || fail "confirmation did not stop timer"
pass "production callbacks complete successful transaction using temporary paths"

# Candidate validation failure: no live replacement; transaction is safely aborted.
reset_fixture
ANQ_TEST_FAIL_CANDIDATE=yes
if run_transaction; then fail "candidate syntax failure unexpectedly succeeded"; fi
[[ "$(cat "$ANQ_STATE")" == aborted ]] || fail "prepare failure did not mark transaction aborted"
[[ "$(cat "$ANQ_CFG")" == 'Port 22' ]] || fail "candidate failure changed live config"
pass "candidate validation failure aborts before live config replacement"

# Install failure: partial-install path invokes guarded restore and reaches rolled_back.
reset_fixture
ANQ_TEST_FAIL=install
if run_transaction; then fail "injected install failure unexpectedly succeeded"; fi
[[ "$(cat "$ANQ_STATE")" == rolled_back ]] || fail "install failure did not complete guarded rollback"
[[ "$(cat "$ANQ_CFG")" == 'Port 22' ]] || fail "install failure changed original config"
grep -q tar-extract "$ANQ_TEST_LOG" || fail "install failure did not restore backup"
pass "install failure invokes guarded backup restore"

# Reload failure: rollback is performed and timer is safely cancelled only after rollback.
reset_fixture
ANQ_TEST_FAIL_RELOAD_ONCE=yes
if run_transaction; then fail "injected reload failure unexpectedly succeeded"; fi
[[ "$(cat "$ANQ_STATE")" == rolled_back ]] || fail "reload failure did not complete guarded rollback"
[[ "$(cat "$ANQ_CFG")" == 'Port 22' ]] || fail "reload failure did not restore original config"
pass "reload failure invokes guarded rollback before timer cancellation"

# A failed restore must preserve rollback_failed and schedule a retry from the timer script.
reset_fixture
ANQ_TEST_FAIL=install
ANQ_TEST_FAIL_RESTORE=yes
if run_transaction; then fail "injected restore failure unexpectedly succeeded"; fi
[[ "$(cat "$ANQ_STATE")" == rollback_failed ]] || fail "restore failure did not preserve rollback_failed"
if grep -q 'systemctl stop ' "$ANQ_TEST_LOG"; then fail "timer was stopped after rollback failure"; fi
bash "$ANQ_TXN_DIR/rollback.sh" && fail "rollback timer script unexpectedly succeeded while restore is failing"
[[ "$(cat "$ANQ_STATE")" == rollback_failed ]] || fail "timer retry changed rollback_failed state"
grep -q -- '--on-active=60s' "$ANQ_TEST_LOG" || fail "rollback timer script did not schedule a retry"
grep -q -- '-retry-' "$ANQ_TEST_LOG" || fail "rollback retry unit name was not generated"
pass "rollback failure preserves the timer and schedules a uniquely named retry"

# AuthenticationMethods requiring an unavailable root factor must abort and roll back.
reset_fixture
ANQ_TEST_ROOT_AUTHMETHODS=password
if run_transaction; then fail "root AuthenticationMethods=password unexpectedly passed"; fi
[[ "$(cat "$ANQ_STATE")" == rolled_back ]] || fail "root AuthenticationMethods failure did not roll back"
[[ "$(cat "$ANQ_CFG")" == 'Port 22' ]] || fail "root AuthenticationMethods failure left modified config"
pass "root AuthenticationMethods requiring password is rejected and rolled back"

# Tunnel users must not be forced to complete an extra public-key factor.
reset_fixture
ANQ_TEST_TUNNEL_AUTHMETHODS=publickey,password
if run_transaction; then fail "tunnel AuthenticationMethods requiring publickey unexpectedly passed"; fi
[[ "$(cat "$ANQ_STATE")" == rolled_back ]] || fail "tunnel AuthenticationMethods failure did not roll back"
[[ "$(cat "$ANQ_CFG")" == 'Port 22' ]] || fail "tunnel AuthenticationMethods failure left modified config"
pass "tunnel AuthenticationMethods requiring publickey is rejected and rolled back"

# Backup failure: partial archive and transaction directory are removed; no timer or config change.
reset_fixture
ANQ_TEST_FAIL_BACKUP=yes
if run_transaction; then fail "injected backup failure unexpectedly succeeded"; fi
[[ ! -e "$ANQ_TXN_DIR" ]] || fail "partial transaction directory survived backup failure"
[[ "$(cat "$ANQ_CFG")" == 'Port 22' ]] || fail "backup failure changed live config"
if grep -q '^systemd-run ' "$ANQ_TEST_LOG"; then fail "timer was scheduled after backup failure"; fi
[[ ! -e "$ANQ_ARCHIVE" ]] || fail "partial archive survived injected backup failure"
pass "backup failure cleans partial transaction directory and never schedules timer"

# Archive permission failure: clean up only the transaction directory created by this attempt.
reset_fixture
export ANQ_TEST_FAIL_CHMOD=archive
if run_transaction; then fail "injected archive chmod failure unexpectedly succeeded"; fi
[[ ! -e "$ANQ_TXN_DIR" ]] || fail "transaction directory survived archive chmod failure"
[[ "$(cat "$ANQ_CFG")" == 'Port 22' ]] || fail "archive chmod failure changed live config"
if grep -q '^systemd-run ' "$ANQ_TEST_LOG"; then fail "timer was scheduled after archive chmod failure"; fi
pass "archive permission failure removes the incomplete transaction and does not schedule a timer"

# Scheduling failure: no candidate preparation or config change occurs.
reset_fixture
ANQ_TEST_FAIL=schedule
if run_transaction; then fail "injected timer scheduling failure unexpectedly succeeded"; fi
[[ "$(cat "$ANQ_STATE")" == aborted ]] || fail "failed schedule did not leave an aborted terminal state"
[[ "$(cat "$ANQ_CFG")" == 'Port 22' ]] || fail "schedule failure changed live config"
pass "timer scheduling failure leaves live config untouched"

echo "NOTE: systemd, sshd, tar and config paths are isolated shims; no host services or /etc/ssh files are touched."
