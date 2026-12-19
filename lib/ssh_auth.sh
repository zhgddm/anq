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


_anq_require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "[错误] 此操作需要 root 权限。"
    return 1
  fi
}

ssh_import_root_key() {
  local key tmp fingerprint auth backup
  _anq_require_root || return 1
  command -v ssh-keygen >/dev/null 2>&1 || { echo "[错误] 缺少 ssh-keygen。"; return 1; }
  echo "请粘贴手机生成的完整 SSH 公钥（单行，通常以 ssh-ed25519 或 ssh-rsa 开头）。"
  read -r -p "公钥: " key
  [[ -n "$key" ]] || { echo "未输入公钥。"; return 1; }
  tmp="$(mktemp)"
  printf '%s\n' "$key" > "$tmp"
  if ! fingerprint="$(ssh-keygen -lf "$tmp" 2>/dev/null)"; then
    rm -f "$tmp"
    echo "[错误] 公钥格式无效，未修改任何文件。"
    return 1
  fi
  auth="/root/.ssh/authorized_keys"
  install -d -o root -g root -m 0700 /root/.ssh
  if [[ -e "$auth" ]]; then
    backup="/opt/anq/backups/root-authorized_keys.$(date +%Y%m%d-%H%M%S)"
    install -D -o root -g root -m 0600 "$auth" "$backup"
  fi
  if [[ -f "$auth" ]] && ssh-keygen -lf "$auth" 2>/dev/null | awk -v fp="$(awk '{print $2}' <<<"$fingerprint")" '$2==fp {found=1} END{exit !found}'; then
    rm -f "$tmp"
    echo "[提示] 该公钥指纹已存在，没有重复添加。"
    return 0
  fi
  touch "$auth"
  cat "$tmp" >> "$auth"
  rm -f "$tmp"
  chown root:root "$auth"
  chmod 0600 "$auth"
  echo "[完成] 公钥已加入 root authorized_keys。"
  echo "指纹：$fingerprint"
  echo "[重要] 现在请另开一个 SSH 会话，用该密钥实际登录 root；不要关闭当前会话。"
}

# Replace a config file atomically on the same filesystem.
# The target remains untouched if preparing the replacement fails.
_anq_atomic_replace() {
  local target="$1" source_file="$2" dir tmp owner group mode
  [[ ! -L "$target" && -f "$target" && -f "$source_file" ]] || return 1
  dir="$(dirname -- "$target")"
  tmp="$(mktemp "$dir/.anq-ssh-config.XXXXXX")" || return 1
  # Preserve owner, mode, ACLs, xattrs and SELinux label where supported.
  if ! cp --attributes-only --preserve=all -- "$target" "$tmp" 2>/dev/null ||
     ! cat -- "$source_file" > "$tmp"; then
    rm -f -- "$tmp"
    return 1
  fi
  if ! mv -f -- "$tmp" "$target"; then
    rm -f -- "$tmp"
    return 1
  fi
}

_anq_get_sshd_value() {
  local sshd_bin="$1" user="$2" key="$3"
  "$sshd_bin" -T -C "user=$user,host=localhost,addr=127.0.0.1" 2>/dev/null |
    awk -v k="$key" '$1==k {print $2; exit}'
}

ssh_apply_root_key_policy() {
  local sshd_bin cfg tunnel_user root_pub root_policy tunnel_pass
  local backup_dir archive rollback_script unit tmp mode
  _anq_require_root || return 1
  sshd_bin="$(_anq_sshd_bin)" || { echo "[错误] 未找到 sshd。"; return 1; }
  command -v systemd-run >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 || {
    echo "[错误] 当前版本要求 systemd，以便设置自动回滚；未修改配置。"; return 1;
  }
  cfg="/etc/ssh/sshd_config"
  [[ -f "$cfg" ]] || { echo "[错误] 未找到 $cfg"; return 1; }
  # Fail closed: this editor only supports a standalone sshd_config.
  # Any Include may load files outside /etc/ssh or use nonstandard names.
  if grep -nE '^[[:space:]]*(Include|Match)[[:space:]]+' "$cfg" 2>/dev/null ||
     grep -RIEq '^[[:space:]]*Match[[:space:]]+' /etc/ssh/sshd_config.d 2>/dev/null; then
    echo "[阻止] 检测到 Include/Match 配置；当前自动应用器无法安全证明所有连接上下文。"
    echo "请先人工审查完整 SSH 配置，本次未修改 SSH。"
    return 1
  fi
  echo "请输入仍需使用密码登录的 TDZ/隧道账号用户名。"
  read -r -p "隧道账号用户名: " tunnel_user
  [[ "$tunnel_user" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]] || { echo "[错误] 用户名格式无效。"; return 1; }
  id "$tunnel_user" >/dev/null 2>&1 || { echo "[错误] 系统中不存在用户 $tunnel_user。"; return 1; }

  root_pub="$(_anq_get_sshd_value "$sshd_bin" root pubkeyauthentication)"
  tunnel_pass="$(_anq_get_sshd_value "$sshd_bin" "$tunnel_user" passwordauthentication)"
  [[ "$root_pub" == yes ]] || { echo "[阻止] root 的公钥认证当前不是 yes。"; return 1; }
  [[ "$tunnel_pass" == yes ]] || { echo "[阻止] 隧道账号 $tunnel_user 的密码认证当前不是 yes；为保护节点账号，不应用策略。"; return 1; }
  [[ "$(_anq_count_root_keys)" -gt 0 ]] || { echo "[阻止] root 尚无可识别的公钥条目。"; return 1; }

  echo
  echo "即将把 root SSH 登录限制为密钥认证。"
  echo "普通用户全局 PasswordAuthentication 不会被关闭。"
  echo "隧道账号 $tunnel_user 当前 PasswordAuthentication：$tunnel_pass"
  echo "应用后将启动 180 秒自动回滚计时器。"
  read -r -p "确认继续请输入 APPLY: " answer
  [[ "$answer" == APPLY ]] || { echo "已取消。"; return 0; }

  backup_dir="/opt/anq/backups/ssh-policy-$(date +%Y%m%d-%H%M%S)"
  install -d -m 0700 "$backup_dir"
  archive="$backup_dir/etc-ssh.tar.gz"
  rollback_script="$backup_dir/rollback.sh"
  tar -czf "$archive" -C / etc/ssh || { echo "[错误] SSH 配置备份失败。"; return 1; }

  cat > "$rollback_script" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail
tar -tzf "$archive" >/dev/null
tar -xzf "$archive" -C /
if ! "$sshd_bin" -t; then
  echo "[回滚错误] 已恢复备份，但恢复后的 sshd 配置检查失败；未重载服务。" >&2
  exit 1
fi
if systemctl list-unit-files ssh.service --no-legend 2>/dev/null | grep -q '^ssh.service'; then
  systemctl reload ssh || systemctl restart ssh
else
  systemctl reload sshd || systemctl restart sshd
fi
EOF
  chmod 0700 "$rollback_script"
  unit="anq-ssh-rollback-$(date +%s)"
  if ! systemd-run --quiet --unit="$unit" --on-active=180s /bin/bash "$rollback_script"; then
    echo "[错误] 无法建立自动回滚计时器，未修改 SSH 配置。"
    return 1
  fi

  tmp="$(mktemp)"
  awk '
    $0=="# ANQ MANAGED ROOT KEY POLICY BEGIN" {skip=1; next}
    $0=="# ANQ MANAGED ROOT KEY POLICY END" {skip=0; next}
    !skip {print}
  ' "$cfg" > "$tmp"
  {
    printf '%s\n' '# ANQ MANAGED ROOT KEY POLICY BEGIN'
    printf '%s\n' 'PermitRootLogin prohibit-password'
    printf '%s\n' '# ANQ MANAGED ROOT KEY POLICY END'
    cat "$tmp"
  } > "$tmp.new"
  rm -f "$tmp"
  if ! "$sshd_bin" -t -f "$tmp.new"; then
    rm -f "$tmp.new"
    echo "[错误] 候选 SSH 配置检查失败；原配置未替换，保留自动回滚计时器。"
    return 1
  fi
  if ! _anq_atomic_replace "$cfg" "$tmp.new"; then
    rm -f "$tmp.new"
    echo "[错误] 无法原子写入 SSH 配置；原配置未主动覆盖，保留自动回滚计时器。"
    return 1
  fi
  rm -f "$tmp.new"

  if ! "$sshd_bin" -t; then
    echo "[错误] sshd -t 失败，立即执行回滚。"
    if "$rollback_script"; then
      systemctl stop "$unit.timer" 2>/dev/null || echo "[警告] 无法取消计时器；它仍可能再次执行回滚。"
    else
      echo "[严重] 立即回滚失败；保留 180 秒自动回滚计时器，请勿手动取消。"
    fi
    return 1
  fi
  root_policy="$(_anq_get_sshd_value "$sshd_bin" root permitrootlogin)"
  tunnel_pass="$(_anq_get_sshd_value "$sshd_bin" "$tunnel_user" passwordauthentication)"
  if [[ "$root_policy" != prohibit-password || "$tunnel_pass" != yes ]]; then
    echo "[错误] 有效配置验证不符合预期（root=$root_policy，隧道密码=$tunnel_pass），执行回滚。"
    if "$rollback_script"; then
      systemctl stop "$unit.timer" 2>/dev/null || echo "[警告] 无法取消计时器；它仍可能再次执行回滚。"
    else
      echo "[严重] 立即回滚失败；保留 180 秒自动回滚计时器，请勿手动取消。"
    fi
    return 1
  fi

  if systemctl list-unit-files ssh.service --no-legend 2>/dev/null | grep -q '^ssh.service'; then
    if ! systemctl reload ssh; then
      echo "[错误] SSH 重载失败，立即执行回滚。"
      if "$rollback_script"; then
        systemctl stop "$unit.timer" 2>/dev/null || echo "[警告] 无法取消计时器；它仍可能再次执行回滚。"
      else
        echo "[严重] 立即回滚失败；保留 180 秒自动回滚计时器，请勿手动取消。"
      fi
      return 1
    fi
  else
    if ! systemctl reload sshd; then
      echo "[错误] SSH 重载失败，立即执行回滚。"
      if "$rollback_script"; then
        systemctl stop "$unit.timer" 2>/dev/null || echo "[警告] 无法取消计时器；它仍可能再次执行回滚。"
      else
        echo "[严重] 立即回滚失败；保留 180 秒自动回滚计时器，请勿手动取消。"
      fi
      return 1
    fi
  fi
  echo
  echo "[已应用] root 仅允许密钥认证；隧道账号密码认证仍为 yes。"
  echo "自动回滚将在 180 秒后执行，除非你确认测试成功。"
  echo "请另开 SSH 会话分别测试：root 密钥登录、root 密码拒绝、隧道账号密码登录。"
  read -r -p "三项均测试成功后输入 CONFIRM 保留修改；否则直接回车等待自动回滚: " answer
  if [[ "$answer" == CONFIRM ]]; then
    systemctl stop "$unit.timer"
    echo "[完成] 已取消自动回滚，SSH 策略保留。备份：$backup_dir"
  else
    echo "[待回滚] 保留自动回滚计时器，请勿手动关闭当前 SSH 会话。"
  fi
}
