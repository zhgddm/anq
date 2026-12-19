#!/usr/bin/env bash
# Failure-injection tests for ANQ's atomic SSH config replacement.
# All files and command shims live under a disposable temporary directory.
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/lib/ssh_auth.sh"

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
real_path="$PATH"
mkdir -p "$work/bin"
target="$work/sshd_config"
source_file="$work/candidate"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
reset_fixture() {
  printf 'original-config\n' > "$target"
  printf 'candidate-config\n' > "$source_file"
  chmod 0600 "$target"
  rm -f "$work/bin/"*
}
assert_original() {
  [[ -f "$target" && "$(cat "$target")" == original-config ]] ||
    fail "target changed after injected $1 failure"
  [[ -z "$(find "$work" -maxdepth 1 -name '.anq-ssh-config.*' -print -quit)" ]] ||
    fail "temporary replacement file leaked after $1 failure"
}

reset_fixture
cat > "$work/bin/cp" <<'SH'
#!/usr/bin/env bash
exit 71
SH
chmod +x "$work/bin/cp"
if PATH="$work/bin:$real_path" _anq_atomic_replace "$target" "$source_file"; then
  fail "cp failure was not propagated"
fi
assert_original cp
pass "copy/metadata failure leaves original config intact"

reset_fixture
cat > "$work/bin/cat" <<'SH'
#!/usr/bin/env bash
exit 72
SH
chmod +x "$work/bin/cat"
if PATH="$work/bin:$real_path" _anq_atomic_replace "$target" "$source_file"; then
  fail "candidate write failure was not propagated"
fi
assert_original cat
pass "candidate write failure leaves original config intact"

reset_fixture
cat > "$work/bin/mv" <<'SH'
#!/usr/bin/env bash
exit 73
SH
chmod +x "$work/bin/mv"
if PATH="$work/bin:$real_path" _anq_atomic_replace "$target" "$source_file"; then
  fail "atomic rename failure was not propagated"
fi
assert_original mv
pass "atomic rename failure leaves original config intact"

reset_fixture
_anq_atomic_replace "$target" "$source_file" || fail "normal atomic replacement failed"
[[ "$(cat "$target")" == candidate-config ]] || fail "successful replacement content mismatch"
pass "normal replacement still succeeds"

echo "NOTE: tests use temporary files and PATH shims only; no host SSH files or services are touched."
