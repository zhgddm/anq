#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

cat > "$work/debian12" <<'EOF'
PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"
ID=debian
VERSION_ID="12"
EOF
ANQ_OS_RELEASE_FILE="$work/debian12"
source "$ROOT_DIR/lib/platform.sh"
[[ "$(_anq_platform_id)" == debian ]] || { echo "FAIL: Debian ID parsing" >&2; exit 1; }
[[ "$(_anq_platform_version)" == 12 ]] || { echo "FAIL: quoted version parsing" >&2; exit 1; }
[[ "$(_anq_platform_support_status "$(_anq_platform_id)" "$(_anq_platform_version)")" == supported ]] || {
  echo "FAIL: Debian 12 support classification" >&2; exit 1;
}

cat > "$work/debian13" <<'EOF'
ID=debian
VERSION_ID=13
EOF
_ANQ_PLATFORM_OS_RELEASE="$work/debian13"
[[ "$(_anq_platform_id)" == debian && "$(_anq_platform_version)" == 13 ]] || {
  echo "FAIL: Debian 13 parsing" >&2; exit 1;
}
[[ "$(_anq_platform_support_status debian 13)" == supported ]] || {
  echo "FAIL: Debian 13 support classification" >&2; exit 1;
}

cat > "$work/ubuntu2204" <<'EOF'
ID=ubuntu
VERSION_ID="22.04"
EOF
_ANQ_PLATFORM_OS_RELEASE="$work/ubuntu2204"
[[ "$(_anq_platform_support_status "$(_anq_platform_id)" "$(_anq_platform_version)")" == supported ]] || {
  echo "FAIL: Ubuntu 22.04 support classification" >&2; exit 1;
}

cat > "$work/ubuntu2404" <<'EOF'
ID=ubuntu
VERSION_ID="24.04"
EOF
_ANQ_PLATFORM_OS_RELEASE="$work/ubuntu2404"
[[ "$(_anq_platform_support_status "$(_anq_platform_id)" "$(_anq_platform_version)")" == supported ]] || {
  echo "FAIL: Ubuntu 24.04 support classification" >&2; exit 1;
}

[[ "$(_anq_platform_support_status debian 11)" == unsupported-version ]] || {
  echo "FAIL: unsupported Debian version classification" >&2; exit 1;
}
[[ "$(_anq_platform_support_status alpine 3.20)" == unsupported-distribution ]] || {
  echo "FAIL: unsupported distribution classification" >&2; exit 1;
}

# Ensure os-release values are parsed as data, not evaluated as shell code.
cat > "$work/untrusted" <<EOF
ID=debian
VERSION_ID=12
MARKER_PATH="$work/should-not-exist"
EOF
_ANQ_PLATFORM_OS_RELEASE="$work/untrusted"
_anq_platform_id >/dev/null
[[ ! -e "$work/should-not-exist" ]] || { echo "FAIL: os-release parser executed file content" >&2; exit 1; }

hint="$(_anq_platform_command_status 'test utility' anq_command_that_does_not_exist yes anq-test-package)"
grep -q 'Debian/Ubuntu 软件包：anq-test-package' <<<"$hint" || {
  echo "FAIL: missing command did not show Debian/Ubuntu package hint" >&2; exit 1;
}

echo "PASS: Debian/Ubuntu release parsing, supported-version matrix, and data-only os-release handling"
