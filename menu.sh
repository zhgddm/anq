#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
source "$ROOT_DIR/lib/ssh_auth.sh"
pause() { read -r -p "按回车返回菜单..." _; }

while true; do
  clear 2>/dev/null || true
  cat <<'EOF'
====================================
          ANQ 主机安全管理
====================================
1. SSH 认证现状检查（只读）
2. SSH root 密钥登录策略预览（只读）
3. 退出
EOF
  read -r -p "请选择: " choice
  case "$choice" in
    1) ssh_auth_audit; pause ;;
    2) ssh_auth_preview; pause ;;
    3|q|Q) exit 0 ;;
    *) echo "无效选项"; sleep 1 ;;
  esac
done
