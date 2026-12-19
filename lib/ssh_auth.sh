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
  if ! sshd_bin="$(_anq_sshd_bin)"; then echo "[错误] 未找到 sshd。"; return 1; fi
  if _anq_have systemctl; then systemctl is-active ssh 2>/dev/null || systemctl is-active sshd 2>/dev/null || true; fi
  echo
  echo "[1] sshd 配置语法"
  if "$sshd_bin" -t; then echo "通过"; else echo "失败：不要应用任何配置"; return 1; fi
  echo
  echo "[2] root 的最终有效认证配置"
  "$sshd_bin" -T -C user=root,host=localhost,addr=127.0.0.1 2>/dev/null | awk '$1 ~ /^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|authenticationmethods|usepam)$/ {print}'
  echo
  echo "[3] 普通用户的最终有效认证配置（抽样）"
  sample_user="$(getent passwd | awk -F: '$3 >= 1000 && $3 < 60000 && $1 != "nobody" {print $1; exit}')"
  if [[ -n "$sample_user" ]]; then
    echo "抽查用户：$sample_user"
    "$sshd_bin" -T -C "user=$sample_user,host=localhost,addr=127.0.0.1" 2>/dev/null | awk '$1 ~ /^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|authenticationmethods|usepam)$/ {print}'
  else echo "未找到普通 UID 用户，跳过抽查。"; fi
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


# Dashboard helpers: read-only detection only.
_anq_count_root_keys() {
  local f="/root/.ssh/authorized_keys"
  if [[ ! -r "$f" ]]; then printf '0'; return; fi
  awk 'NF && $1 !~ /^#/ && $1 ~ /^(ssh-|ecdsa-|sk-)/ {n++} END {print n+0}' "$f"
}

_anq_firewall_components() {
  local state
  if command -v ufw >/dev/null 2>&1; then
    state="$(ufw status 2>/dev/null | head -n 1)"
    printf 'UFW：%s\n' "${state:-已安装，状态未知}"
  else printf 'UFW：未安装\n'; fi

  if command -v firewall-cmd >/dev/null 2>&1; then
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then state="运行中"; else state="已安装，未运行/未确认"; fi
    printf 'firewalld：%s\n' "$state"
  else printf 'firewalld：未安装\n'; fi

  if command -v nft >/dev/null 2>&1; then
    if nft list ruleset 2>/dev/null | grep -qE '^[[:space:]]*(table|chain|rule|type|hook)'; then state="检测到规则"; else state="已安装，未检测到规则"; fi
    printf 'nftables：%s\n' "$state"
  else printf 'nftables：未安装\n'; fi

  if command -v iptables >/dev/null 2>&1; then
    if iptables -S 2>/dev/null | grep -qE '^-A |^-P '; then state="检测到规则/策略"; else state="已安装，未检测到规则"; fi
    printf 'iptables：%s\n' "$state"
  else printf 'iptables：未安装\n'; fi
}

_anq_firewall_status() {
  local found=()
  if command -v ufw >/dev/null 2>&1; then
    if ufw status 2>/dev/null | grep -q 'Status: active'; then found+=("UFW 活跃"); fi
  fi
  if command -v firewall-cmd >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then found+=("firewalld 运行中"); fi
  if command -v nft >/dev/null 2>&1 && nft list ruleset 2>/dev/null | grep -qE '^[[:space:]]*(table|chain|rule|type|hook)'; then found+=("nftables 有规则"); fi
  if command -v iptables >/dev/null 2>&1 && iptables -S 2>/dev/null | grep -qE '^-A |^-P '; then found+=("iptables 有规则"); fi
  if [[ ${#found[@]} -gt 0 ]]; then
    local IFS='；'
    printf '%s' "${found[*]}"
  else
    printf '未检测到活跃防火墙规则（不代表主机无过滤）'
  fi
}

ssh_auth_status_detail() {
  local sshd_bin cfg pass pub root_login keys
  echo "========== SSH 密钥登录管理 =========="
  if ! sshd_bin="$(_anq_sshd_bin 2>/dev/null)"; then
    echo "SSH：未检测到 sshd"
    return
  fi
  if ! cfg="$("$sshd_bin" -T 2>/dev/null)"; then
    echo "SSH：无法读取有效配置"
    return
  fi
  pass="$(awk '$1=="passwordauthentication"{print $2;exit}' <<<"$cfg")"
  pub="$(awk '$1=="pubkeyauthentication"{print $2;exit}' <<<"$cfg")"
  root_login="$(awk '$1=="permitrootlogin"{print $2;exit}' <<<"$cfg")"
  keys="$(_anq_count_root_keys)"
  printf '密码登录（全局有效值）：%s\n' "${pass:-未知}"
  printf '公钥认证（全局有效值）：%s\n' "${pub:-未知}"
  printf 'root 登录策略：%s\n' "${root_login:-未知}"
  printf 'root authorized_keys 公钥条目：%s\n' "$keys"
  echo "提示：公钥条目数量不等于已验证可登录；需实际建立第二个 SSH 会话验证。"
}
