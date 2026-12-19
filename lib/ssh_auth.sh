#!/usr/bin/env bash
# ANQ SSH authentication audit and safe policy preview.
# Read-only in the initial release.

_anq_have() { command -v "$1" >/dev/null 2>&1; }
_anq_sshd_bin() {
  if _anq_have sshd; then command -v sshd
  elif [[ -x /usr/sbin/sshd ]]; then printf '%s\n' /usr/sbin/sshd
  else return 1
  fi
}

ssh_auth_audit() {
  local sshd_bin sample_user
  echo "===== SSH 服务与配置审计（只读） ====="
  if ! sshd_bin="$(_anq_sshd_bin)"; then
    echo "[错误] 未找到 sshd。"
    return 1
  fi
  if _anq_have systemctl; then
    systemctl is-active ssh 2>/dev/null || systemctl is-active sshd 2>/dev/null || true
  fi
  echo
  echo "[1] sshd 配置语法"
  if "$sshd_bin" -t; then echo "通过"; else echo "失败：不要应用任何配置"; return 1; fi
  echo
  echo "[2] root 的最终有效认证配置"
  "$sshd_bin" -T -C user=root,host=localhost,addr=127.0.0.1 2>/dev/null |
    awk '$1 ~ /^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|authenticationmethods|usepam)$/ {print}'
  echo
  echo "[3] 普通用户的最终有效认证配置（抽样）"
  sample_user="$(getent passwd | awk -F: '$3 >= 1000 && $3 < 60000 && $1 != "nobody" {print $1; exit}')"
  if [[ -n "$sample_user" ]]; then
    echo "抽查用户：$sample_user"
    "$sshd_bin" -T -C "user=$sample_user,host=localhost,addr=127.0.0.1" 2>/dev/null |
      awk '$1 ~ /^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|authenticationmethods|usepam)$/ {print}'
  else
    echo "未找到普通 UID 用户，跳过抽查。"
  fi
  echo
  echo "[4] 主配置中的相关指令"
  grep -nE '^[[:space:]]*(Include|Match|PermitRootLogin|PasswordAuthentication|KbdInteractiveAuthentication|PubkeyAuthentication)[[:space:]]' /etc/ssh/sshd_config 2>/dev/null || true
  echo
  echo "说明：只读审计不证明网络侧节点一定可连通；需另行用真实隧道账号测试。"
}

ssh_auth_preview() {
  cat <<'EOF'
===== ANQ root 密钥登录策略预览 =====
目标：
  root: PermitRootLogin prohibit-password
  普通用户: PasswordAuthentication 保持原有效值（不做全局关闭）

当前版本只预览，不写配置、不重载 SSH。
应用前必须确认：
  1. root 公钥登录已在第二个 SSH 会话中实测成功；
  2. 已识别 Include / Match 顺序与发行版配置布局；
  3. 已备份完整 sshd 配置及 drop-in；
  4. sshd -t 和 sshd -T -C 分别验证 root 与隧道用户；
  5. 保留当前会话，并准备定时回滚。
EOF
}
