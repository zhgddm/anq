#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
source "$ROOT_DIR/lib/ssh_auth.sh"
declare -F ssh_auth_audit >/dev/null
declare -F ssh_auth_preview >/dev/null
echo "PASS: SSH 审计与预览函数已加载"
echo "注意：本测试不修改系统配置；真实 sshd 行为需在 Debian/Ubuntu 测试机验证。"
