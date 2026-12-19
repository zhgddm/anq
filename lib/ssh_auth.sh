#!/usr/bin/env bash
# ANQ SSH authentication audit and safe policy preview.
# Read-only in the initial release.


_ANQ_AUTH_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$_ANQ_AUTH_DIR/ssh_transaction.sh"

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

_anq_iptables_has_filtering() {
  local bin="$1"
  "$bin" -S 2>/dev/null | awk '
    /^-A[[:space:]]/ { found=1 }
    /^-P[[:space:]]+(INPUT|OUTPUT|FORWARD)[[:space:]]+(DROP|REJECT)$/ { found=1 }
    END { exit !found }
  '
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
    if nft list ruleset 2>/dev/null | grep -qE '^[[:space:]]*(table|chain|type|hook)'; then state="检测到规则集（需确认过滤策略）"; else state="已安装，未检测到规则集"; fi
    printf 'nftables：%s\n' "$state"
  else printf 'nftables：未安装\n'; fi

  if command -v iptables >/dev/null 2>&1; then
    if _anq_iptables_has_filtering iptables; then state="检测到 IPv4 过滤规则/拒绝策略"; else state="未检测到 IPv4 过滤规则"; fi
    printf 'iptables：%s\n' "$state"
  else printf 'iptables：未安装\n'; fi

  if command -v ip6tables >/dev/null 2>&1; then
    if _anq_iptables_has_filtering ip6tables; then state="检测到 IPv6 过滤规则/拒绝策略"; else state="未检测到 IPv6 过滤规则"; fi
    printf 'ip6tables：%s\n' "$state"
  else printf 'ip6tables：未安装\n'; fi
}

_anq_firewall_status() {
  local found=()
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then found+=("UFW 活跃"); fi
  if command -v firewall-cmd >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then found+=("firewalld 运行中"); fi
  if command -v nft >/dev/null 2>&1 && nft list ruleset 2>/dev/null | grep -qE '^[[:space:]]*(table|chain|type|hook)'; then found+=("nftables 配置存在（不代表策略有效）"); fi
  if command -v iptables >/dev/null 2>&1 && _anq_iptables_has_filtering iptables; then found+=("iptables IPv4 过滤规则"); fi
  if command -v ip6tables >/dev/null 2>&1 && _anq_iptables_has_filtering ip6tables; then found+=("ip6tables IPv6 过滤规则"); fi
  if [[ ${#found[@]} -gt 0 ]]; then
    local IFS='；'
    printf '%s' "${found[*]}"
  else
    printf '未检测到活跃防火墙管理器或过滤规则（不代表主机无过滤）'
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
  local key tmp fingerprint auth backup sshdir backup_root backup_dir new_auth fp
  _anq_require_root || return 1
  command -v ssh-keygen >/dev/null 2>&1 || { echo "[错误] 缺少 ssh-keygen。"; return 1; }
  echo "请粘贴手机生成的完整 SSH 公钥（单行，通常以 ssh-ed25519 或 ssh-rsa 开头）。"
  read -r -p "公钥: " key
  [[ -n "$key" ]] || { echo "未输入公钥。"; return 1; }

  tmp="$(mktemp)" || return 1
  if ! printf '%s\n' "$key" > "$tmp"; then
    rm -f -- "$tmp"
    return 1
  fi
  if ! fingerprint="$(ssh-keygen -lf "$tmp" 2>/dev/null)"; then
    rm -f -- "$tmp"
    echo "[错误] 公钥格式无效，未修改任何文件。"
    return 1
  fi

  sshdir="/root/.ssh"
  auth="$sshdir/authorized_keys"
  if [[ -L /root/.ssh || ( -e /root/.ssh && ! -d /root/.ssh ) ]]; then
    rm -f -- "$tmp"
    echo "[阻止] /root/.ssh 是符号链接或非目录；未修改任何文件。"
    return 1
  fi
  install -d -o root -g root -m 0700 "$sshdir" || { rm -f -- "$tmp"; return 1; }
  chown root:root "$sshdir" && chmod 0700 "$sshdir" || { rm -f -- "$tmp"; return 1; }

  if [[ -L "$auth" || ( -e "$auth" && ! -f "$auth" ) ]]; then
    rm -f -- "$tmp"
    echo "[阻止] authorized_keys 是符号链接或非普通文件；未修改任何文件。"
    return 1
  fi

  fp="$(awk '{print $2}' <<<"$fingerprint")"
  if [[ -f "$auth" ]] && ssh-keygen -lf "$auth" 2>/dev/null |
      awk -v fp="$fp" '$2==fp {found=1} END{exit !found}'; then
    rm -f -- "$tmp"
    echo "[提示] 该公钥指纹已存在，没有重复添加。"
    return 0
  fi

  backup_root="/opt/anq"
  backup_dir="$backup_root/backups"
  if [[ -L "$backup_root" || ( -e "$backup_root" && ! -d "$backup_root" ) ||
        -L "$backup_dir" || ( -e "$backup_dir" && ! -d "$backup_dir" ) ]]; then
    rm -f -- "$tmp"
    echo "[阻止] 备份路径存在符号链接或非目录；未修改 authorized_keys。"
    return 1
  fi
  install -d -o root -g root -m 0700 "$backup_dir" || { rm -f -- "$tmp"; return 1; }
  chown root:root "$backup_dir" && chmod 0700 "$backup_dir" || { rm -f -- "$tmp"; return 1; }

  if [[ -f "$auth" ]]; then
    backup="$backup_dir/root-authorized_keys.$(date +%Y%m%d-%H%M%S)-$$"
    if ! install -o root -g root -m 0600 "$auth" "$backup"; then
      rm -f -- "$tmp"
      echo "[错误] 无法备份现有 authorized_keys；未修改原文件。"
      return 1
    fi
  fi

  # Build a new regular file in the same directory and rename it over the
  # destination. This avoids following a hard-linked authorized_keys inode.
  new_auth="$(mktemp "$sshdir/.authorized_keys.anq.XXXXXX")" || {
    rm -f -- "$tmp"
    return 1
  }
  if [[ -f "$auth" ]] && ! cat -- "$auth" > "$new_auth"; then
    rm -f -- "$tmp" "$new_auth"
    return 1
  fi
  if ! cat -- "$tmp" >> "$new_auth" ||
     ! chown root:root "$new_auth" ||
     ! chmod 0600 "$new_auth" ||
     ! mv -f -- "$new_auth" "$auth"; then
    rm -f -- "$tmp" "$new_auth"
    echo "[错误] 原子写入失败；原 authorized_keys 保持不变。"
    return 1
  fi
  rm -f -- "$tmp"
  echo "[完成] 公钥已加入 root authorized_keys。"
  echo "指纹：$fingerprint"
  [[ -z "$backup" ]] || echo "原文件备份：$backup"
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

# Accept ordinary in-tree Include layouts (notably Debian/Ubuntu drop-ins),
# but reject Match blocks, symlinked config trees, and includes escaping /etc/ssh.
_anq_ssh_path_has_symlink_component() {
  local root="$1" path="$2" current="$1" rest component
  local -a components
  [[ "$path" == "$root/"* ]] || return 1
  rest="${path#"$root/"}"
  IFS='/' read -r -a components <<< "$rest"
  for component in "${components[@]}"; do
    [[ -n "$component" ]] || continue
    current="$current/$component"
    [[ ! -L "$current" ]] || return 0
  done
  return 1
}

# Recursively inspect only sshd_config and files reached through its Include
# directives. ssh_config is deliberately excluded: it belongs to the SSH client.
_anq_ssh_scan_config_file() {
  local root="$1" file="$2" canonical line rest pattern candidate match rc
  local -a patterns
  _anq_ssh_path_has_symlink_component "$root" "$file" && {
    echo "[阻止] SSH Include 路径包含符号链接：$file" >&2
    return 1
  }
  canonical="$(readlink -f -- "$file")" || return 1
  [[ "$canonical" == "$root/"* && -f "$canonical" ]] || {
    echo "[阻止] SSH Include 目标不在配置目录内或不是普通文件：$file" >&2
    return 1
  }
  [[ -z "${_ANQ_SSH_SCAN_VISITED[$canonical]+x}" ]] || return 0
  _ANQ_SSH_SCAN_VISITED["$canonical"]=1

  if grep -Eq '^[[:space:]]*Match[[:space:]]+' "$canonical" 2>/dev/null; then
    echo "[阻止] sshd 配置树中存在 Match；当前应用器不自动改写该布局。" >&2
    return 1
  else
    rc=$?
    [[ "$rc" -eq 1 ]] || {
      echo "[阻止] 无法完整读取 SSH 配置文件：$canonical" >&2
      return 1
    }
  fi

  while IFS= read -r line; do
    line="${line%%#*}"
    [[ "$line" =~ ^[[:space:]]*Include[[:space:]]+ ]] || continue
    rest="${line#*Include}"
    [[ "$rest" != *'"'* && "$rest" != *"'"* ]] || {
      echo "[阻止] Include 使用引号路径，当前安全扫描器不自动解析。" >&2
      return 1
    }
    read -r -a patterns <<< "$rest"
    for pattern in "${patterns[@]}"; do
      if [[ "$pattern" == /* ]]; then
        candidate="$pattern"
      else
        candidate="$root/$pattern"
      fi
      [[ "$candidate" == "$root/"* &&
         ! "$candidate" =~ (^|/)\.\.(/|$) ]] || {
        echo "[阻止] Include 指向 SSH 配置目录之外或包含路径回退：$pattern" >&2
        return 1
      }
      while IFS= read -r match; do
        [[ -n "$match" ]] || continue
        _anq_ssh_scan_config_file "$root" "$match" || return 1
      done < <(compgen -G "$candidate" || true)
    done
  done < <(awk '{line=$0; sub(/[[:space:]]*#.*/, "", line); if (line ~ /^[[:space:]]*Include[[:space:]]+/) print line}' "$canonical")
}

_anq_ssh_config_layout_supported() {
  local root="${1:-/etc/ssh}"
  [[ -d "$root" && ! -L "$root" ]] || {
    echo "[阻止] SSH 配置目录不存在或为符号链接。" >&2
    return 1
  }
  root="$(readlink -f -- "$root")" || return 1
  [[ -f "$root/sshd_config" && ! -L "$root/sshd_config" ]] || {
    echo "[阻止] sshd_config 不存在、不是普通文件或为符号链接。" >&2
    return 1
  }
  declare -gA _ANQ_SSH_SCAN_VISITED=()
  _anq_ssh_scan_config_file "$root" "$root/sshd_config"
}

_anq_get_sshd_value() {
  local sshd_bin="$1" user="$2" key="$3"
  "$sshd_bin" -T -C "user=$user,host=localhost,addr=127.0.0.1" 2>/dev/null |
    awk -v k="$key" '$1==k {print $2; exit}'
}

_anq_prod_backup() {
  local txn_parent="${ANQ_TXN_DIR%/*}"
  [[ "$txn_parent" != "$ANQ_TXN_DIR" ]] || {
    echo "[事务] 备份目录路径无效。" >&2
    return 1
  }
  [[ ! -L /opt && ! -L /opt/anq && ! -L "$txn_parent" &&
     ( ! -e "$txn_parent" || -d "$txn_parent" ) ]] || {
    echo "[事务] 备份父目录是符号链接或非目录，拒绝继续。" >&2
    return 1
  }
  install -d -o root -g root -m 0700 "$txn_parent" || return 1
  chown root:root "$txn_parent" && chmod 0700 "$txn_parent" || return 1

  # mkdir is exclusive: never remove a directory another process created
  # after our initial check. Only clean up after this call created it.
  if ! mkdir -m 0700 -- "$ANQ_TXN_DIR"; then
    echo "[事务] 事务目录已存在或无法创建，拒绝复用。" >&2
    return 1
  fi
  if ! tar -czf "$ANQ_ARCHIVE" -C / etc/ssh; then
    rm -rf -- "$ANQ_TXN_DIR"
    echo "[事务] SSH 配置备份失败，已清理本次不完整事务目录。" >&2
    return 1
  fi
  if ! chmod 0600 "$ANQ_ARCHIVE"; then
    rm -rf -- "$ANQ_TXN_DIR"
    echo "[事务] 无法设置备份文件权限，已清理本次事务目录。" >&2
    return 1
  fi
}
_anq_prod_schedule() {
  local rollback_script="$ANQ_TXN_DIR/rollback.sh"
  install -m 0600 "$_ANQ_AUTH_DIR/ssh_transaction.sh" "$ANQ_TXN_DIR/ssh_transaction.sh" || return 1
  if ! cat > "$rollback_script" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail
source "$ANQ_TXN_DIR/ssh_transaction.sh"
_anq_timer_restore() {
  tar -tzf "$ANQ_ARCHIVE" >/dev/null || return 1
  tar -xzf "$ANQ_ARCHIVE" -C / || return 1
  "$ANQ_SSHD_BIN" -t || return 1
  if systemctl list-unit-files ssh.service --no-legend 2>/dev/null | grep -q '^ssh.service'; then
    systemctl reload ssh || systemctl restart ssh || return 1
  else
    systemctl reload sshd || systemctl restart sshd || return 1
  fi
}
if ! _anq_rollback_guarded "$ANQ_LOCK" "$ANQ_STATE" _anq_timer_restore; then
  if [[ "\$(cat -- "$ANQ_STATE" 2>/dev/null || true)" == rollback_failed ]]; then
    retry_unit="$ANQ_UNIT-retry-\$(date +%s%N)-\$\$"
    systemd-run --quiet --unit="\$retry_unit" --on-active=60s /bin/bash "\$0" ||
      echo "[严重] 回滚失败且无法安排重试；需要人工介入。" >&2
  fi
  exit 1
fi
EOF
  then
    return 1
  fi
  chmod 0700 "$rollback_script" || return 1
  printf '%s\n' pending > "$ANQ_STATE" || return 1
  chmod 0600 "$ANQ_STATE" || return 1
  : > "$ANQ_LOCK" || return 1
  chmod 0600 "$ANQ_LOCK" || return 1
  if systemd-run --quiet --unit="$ANQ_UNIT" --on-active=180s /bin/bash "$rollback_script"; then
    return 0
  fi
  _anq_state_write "$ANQ_STATE" aborted || true
  systemctl stop "$ANQ_UNIT.timer" 2>/dev/null || true
  return 1
}
_anq_prod_prepare() {
  ANQ_TMP="$(mktemp)" || return 1
  ANQ_CANDIDATE="$ANQ_TMP.new"
  awk '
    $0=="# ANQ MANAGED ROOT KEY POLICY BEGIN" {skip=1; next}
    $0=="# ANQ MANAGED ROOT KEY POLICY END" {skip=0; next}
    !skip {print}
  ' "$ANQ_CFG" > "$ANQ_TMP" || return 1
  {
    printf '%s\n' '# ANQ MANAGED ROOT KEY POLICY BEGIN'
    printf '%s\n' 'PermitRootLogin prohibit-password'
    printf '%s\n' '# ANQ MANAGED ROOT KEY POLICY END'
    cat "$ANQ_TMP"
  } > "$ANQ_CANDIDATE" || return 1
  rm -f "$ANQ_TMP"
  "$ANQ_SSHD_BIN" -t -f "$ANQ_CANDIDATE"
}
_anq_prod_install() {
  _anq_atomic_replace "$ANQ_CFG" "$ANQ_CANDIDATE" || return 1
  rm -f "$ANQ_CANDIDATE"
}
_anq_prod_validate() {
  local rp tp rpub rmethods tmethods
  "$ANQ_SSHD_BIN" -t || return 1
  rp="$(_anq_get_sshd_value "$ANQ_SSHD_BIN" root permitrootlogin)"
  rpub="$(_anq_get_sshd_value "$ANQ_SSHD_BIN" root pubkeyauthentication)"
  rmethods="$(_anq_get_sshd_value "$ANQ_SSHD_BIN" root authenticationmethods)"
  tp="$(_anq_get_sshd_value "$ANQ_SSHD_BIN" "$ANQ_TUNNEL_USER" passwordauthentication)"
  tmethods="$(_anq_get_sshd_value "$ANQ_SSHD_BIN" "$ANQ_TUNNEL_USER" authenticationmethods)"

  # Fail closed when AuthenticationMethods would prevent a usable key-only
  # root path or would force an additional factor for password tunnel users.
  [[ ( "$rp" == prohibit-password || "$rp" == without-password ) && "$rpub" == yes &&
     ( "$rmethods" == any || "$rmethods" == publickey ) &&
     "$tp" == yes && ( "$tmethods" == any || "$tmethods" == password ) ]] || {
    echo "[验证失败] root策略=$rp，root公钥=$rpub，root认证方法=$rmethods；隧道密码=$tp，隧道认证方法=$tmethods" >&2
    return 1
  }
}
_anq_prod_reload() {
  if systemctl list-unit-files ssh.service --no-legend 2>/dev/null | grep -q '^ssh.service'; then
    systemctl reload ssh
  else
    systemctl reload sshd
  fi
}
_anq_prod_restore() {
  tar -tzf "$ANQ_ARCHIVE" >/dev/null || return 1
  tar -xzf "$ANQ_ARCHIVE" -C / || return 1
  "$ANQ_SSHD_BIN" -t || return 1
  if systemctl list-unit-files ssh.service --no-legend 2>/dev/null | grep -q '^ssh.service'; then
    systemctl reload ssh || systemctl restart ssh
  else
    systemctl reload sshd || systemctl restart sshd
  fi
}
_anq_prod_rollback() { _anq_rollback_guarded "$ANQ_LOCK" "$ANQ_STATE" _anq_prod_restore; }
_anq_prod_cancel() { _anq_cancel_guarded "$ANQ_LOCK" "$ANQ_STATE" "$ANQ_UNIT"; }
_anq_prod_confirm() {
  echo
  echo "[已应用] root 仅允许密钥认证；普通隧道账号密码认证仍为 yes。"
  echo "请另开 SSH 会话分别测试：root 密钥登录、root 密码拒绝、隧道账号密码登录。"
  read -r -p "三项均测试成功后输入 CONFIRM 保留修改；否则直接回车等待自动回滚: " answer
  [[ "$answer" == CONFIRM ]] || return 1
  _anq_confirm_guarded "$ANQ_LOCK" "$ANQ_STATE" "$ANQ_UNIT"
}
ssh_apply_root_key_policy() {
  local sshd_bin cfg tunnel_user root_pub tunnel_pass answer rc
  _anq_require_root || return 1
  sshd_bin="$(_anq_sshd_bin)" || { echo "[错误] 未找到 sshd。"; return 1; }
  command -v systemd-run >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 &&
    command -v flock >/dev/null 2>&1 || { echo "[错误] 缺少 systemd-run/systemctl/flock；未修改配置。"; return 1; }
  cfg="/etc/ssh/sshd_config"
  [[ -f "$cfg" && ! -L "$cfg" ]] || { echo "[错误] 主配置不存在或为符号链接。"; return 1; }
  _anq_ssh_config_layout_supported /etc/ssh || {
    echo "[阻止] 当前 SSH Include/Match 布局未通过安全检查，本次未修改 SSH。"
    return 1
  }
  echo "请输入仍需使用密码登录的 TDZ/隧道账号用户名。"
  read -r -p "隧道账号用户名: " tunnel_user
  [[ "$tunnel_user" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]] || { echo "[错误] 用户名格式无效。"; return 1; }
  id "$tunnel_user" >/dev/null 2>&1 || { echo "[错误] 系统中不存在用户 $tunnel_user。"; return 1; }
  root_pub="$(_anq_get_sshd_value "$sshd_bin" root pubkeyauthentication)"
  tunnel_pass="$(_anq_get_sshd_value "$sshd_bin" "$tunnel_user" passwordauthentication)"
  [[ "$root_pub" == yes ]] || { echo "[阻止] root 公钥认证当前不是 yes。"; return 1; }
  [[ "$tunnel_pass" == yes ]] || { echo "[阻止] 隧道账号密码认证不是 yes；拒绝应用。"; return 1; }
  [[ "$(_anq_count_root_keys)" -gt 0 ]] || { echo "[阻止] root 尚无可识别公钥。"; return 1; }
  echo
  echo "目标：PermitRootLogin prohibit-password；不关闭普通账号密码认证。"
  echo "将备份 /etc/ssh，并设置 180 秒自动回滚。"
  read -r -p "确认继续请输入 APPLY: " answer
  [[ "$answer" == APPLY ]] || { echo "已取消。"; return 0; }

  ANQ_SSHD_BIN="$sshd_bin"
  ANQ_CFG="$cfg"
  ANQ_TUNNEL_USER="$tunnel_user"
  ANQ_TXN_ID="ssh-root-policy-$(date +%s%N)-$$"
  ANQ_TXN_DIR="/opt/anq/backups/$ANQ_TXN_ID"
  ANQ_ARCHIVE="$ANQ_TXN_DIR/etc-ssh.tar.gz"
  ANQ_STATE="$ANQ_TXN_DIR/state"
  ANQ_LOCK="$ANQ_TXN_DIR/lock"
  ANQ_UNIT="anq-rollback-$ANQ_TXN_ID"
  ANQ_TMP=""
  ANQ_CANDIDATE=""
  if _anq_policy_transaction _anq_prod_backup _anq_prod_schedule _anq_prod_prepare \
    _anq_prod_install _anq_prod_validate _anq_prod_reload _anq_prod_rollback \
    _anq_prod_cancel _anq_prod_confirm; then
    rc=0
  else
    rc=$?
  fi
  [[ -n "$ANQ_TMP" ]] && rm -f "$ANQ_TMP"
  [[ -n "$ANQ_CANDIDATE" ]] && rm -f "$ANQ_CANDIDATE"
  if [[ "$rc" -eq 0 ]]; then
    echo "[完成] 事务已确认保留。备份与状态：$ANQ_TXN_DIR"
  elif [[ "$rc" -eq 15 ]]; then
    echo "[待回滚] 未确认；自动回滚保持启用。不要手动停止 timer。"
  fi
  return "$rc"
}
