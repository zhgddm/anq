#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/etc" "$tmp/bin"
cat >"$tmp/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/bash
admin2:x:0:0:extra:/root:/bin/bash
tunnel:x:1001:1001:tunnel:/home/tunnel:/bin/bash
EOF
cat >"$tmp/etc/shadow" <<'EOF'
root:$6$hash:1:0:99999:7:::
emptyuser::1:0:99999:7:::
EOF
cat >"$tmp/etc/group" <<'EOF'
root:x:0:
EOF
cat >"$tmp/etc/gshadow" <<'EOF'
root:*::
EOF
chmod 644 "$tmp/etc/shadow"
cat >"$tmp/bin/sshd" <<'EOF'
#!/usr/bin/env bash
cat <<'CONFIG'
permitrootlogin yes
pubkeyauthentication yes
passwordauthentication yes
permitemptypasswords yes
maxauthtries 6
logingracetime 120
CONFIG
EOF
chmod +x "$tmp/bin/sshd"
cat >"$tmp/bin/journalctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' 'Failed password for invalid user test from 203.0.113.8' 'Accepted publickey for root'
EOF
chmod +x "$tmp/bin/journalctl"
export PATH="$tmp/bin:$PATH"

source "$ROOT/lib/system_audit.sh"
_anq_sshd_bin() { printf '%s\n' "$tmp/bin/sshd"; }
export ANQ_SYSTEM_AUDIT_ROOT="$tmp"
output="$(_anq_system_security_audit)"
grep -Fq 'root, admin2' <<<"$output"
grep -Fq '除 root 外还存在 UID 0 账号' <<<"$output"
grep -Fq '空密码字段账号：emptyuser' <<<"$output"
grep -Fq '/etc/shadow 对组或其他用户开放' <<<"$output"
grep -Fq 'permitrootlogin：yes' <<<"$output"
grep -Fq 'sshd 允许空密码认证' <<<"$output"
grep -Fq '全局密码认证已开启' <<<"$output"
grep -Fq '匹配事件数：1' <<<"$output"
printf 'PASS: read-only host security baseline detects UID 0, empty-password, file-mode, SSH and auth-log conditions\n'
