#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
source "$ROOT_DIR/lib/fail2ban_audit.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
export PATH="$work/bin:$PATH"

cat > "$work/bin/systemctl" <<'SH'
#!/usr/bin/env bash
case "$1" in
  is-active) exit 0 ;;
  is-enabled) echo enabled; exit 0 ;;
  *) exit 0 ;;
esac
SH
cat > "$work/bin/fail2ban-client" <<'SH'
#!/usr/bin/env bash
case "$1" in
  version) echo "1.1.0-test" ;;
  ping) echo "Server replied: pong" ;;
  status)
    if [[ "$#" -eq 1 ]]; then
      cat <<'OUT'
Status
|- Number of jail:  2
`- Jail list: sshd, nginx-http-auth
OUT
    elif [[ "$2" == "sshd" ]]; then
      cat <<'OUT'
Status for the jail: sshd
|- Filter
|  |- Currently failed: 1
|  `- Total failed: 12
`- Actions
   |- Currently banned: 2
   |- Total banned: 5
   `- Banned IP list: 192.0.2.10 198.51.100.20
OUT
    elif [[ "$2" == "nginx-http-auth" ]]; then
      echo "Status for the jail: nginx-http-auth"
    else
      exit 2
    fi
    ;;
  -t) echo "OK: configuration test is successful" ;;
  *) exit 2 ;;
esac
SH
chmod +x "$work/bin/"*

out="$(_anq_fail2ban_overview)"
grep -Fq '服务状态：运行中' <<<"$out" || { echo "FAIL: service state missing" >&2; exit 1; }
grep -Fq 'Server replied: pong' <<<"$out" || { echo "FAIL: client ping missing" >&2; exit 1; }

out="$(_anq_fail2ban_jails)"
grep -Fq 'Jail list: sshd, nginx-http-auth' <<<"$out" || { echo "FAIL: jail list missing" >&2; exit 1; }
grep -Fq 'Currently banned: 2' <<<"$out" || { echo "FAIL: jail ban stats missing" >&2; exit 1; }
grep -Fq '192.0.2.10' <<<"$out" || { echo "FAIL: banned IP list missing" >&2; exit 1; }
grep -Fq 'nginx-http-auth jail 详情' <<<"$out" || { echo "FAIL: second jail detail missing" >&2; exit 1; }

out="$(_anq_fail2ban_config_audit)"
grep -Fq 'configuration test is successful' <<<"$out" || { echo "FAIL: config test output missing" >&2; exit 1; }

echo "PASS: read-only Fail2ban service, jail, ban statistics and config-test inspection"
