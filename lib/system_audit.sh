#!/usr/bin/env bash
# ANQ read-only host security baseline. Never changes accounts, files, services or firewall rules.

_ANQ_SYSTEM_ROOT="${ANQ_SYSTEM_AUDIT_ROOT:-/}"

_anq_sys_path() {
  local path="$1" root="${ANQ_SYSTEM_AUDIT_ROOT:-$_ANQ_SYSTEM_ROOT}"
  printf '%s%s' "${root%/}" "$path"
}

_anq_sys_file_mode() {
  local path="$1" label="$2" full mode owner
  full="$(_anq_sys_path "$path")"
  if [[ ! -e "$full" || -L "$full" ]]; then
    printf '[不可检查] %s：文件不存在或为符号链接\n' "$label"
    return 0
  fi
  if ! mode="$(stat -c '%a' -- "$full" 2>/dev/null)" ||
     ! owner="$(stat -c '%U:%G' -- "$full" 2>/dev/null)"; then
    printf '[不可检查] %s：无法读取元数据\n' "$label"
    return 0
  fi
  printf '%s：权限 %s，属主 %s\n' "$label" "$mode" "$owner"
  if [[ "$path" == /etc/shadow || "$path" == /etc/gshadow ]]; then
    if [[ "$mode" =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 077) != 0 )); then
      printf '  [警告] %s 对组或其他用户开放了权限位，请人工核对发行版默认权限。\n' "$label"
    fi
  fi
}

_anq_sys_sshd_value() {
  local config="$1" key="$2"
  awk -v key="$key" '$1 == key { $1=""; sub(/^[[:space:]]+/, ""); print; exit }' <<<"$config"
}

_anq_system_security_audit() {
  local root_passwd root_shadow uid0 empty_pw sshd_bin ssh_cfg value journal failures
  echo '========== ANQ 主机安全基线（只读） =========='
  echo '本报告只提示需要人工核对的项目；不会修改账号、文件、服务或防火墙。'
  echo

  root_passwd="$(_anq_sys_path /etc/passwd)"
  root_shadow="$(_anq_sys_path /etc/shadow)"
  if [[ -r "$root_passwd" && ! -L "$root_passwd" ]]; then
    uid0="$(awk -F: '$3 == 0 { if (n++) printf ", "; printf "%s", $1 } END { if (n) print ""; else print "未发现 UID 0 账号" }' "$root_passwd")"
    printf 'UID 0 账号：%s\n' "$uid0"
    if awk -F: '$3 == 0 { n++ } END { exit !(n > 1) }' "$root_passwd"; then
      echo '  [警告] 除 root 外还存在 UID 0 账号，请确认是否为预期的管理账号。'
    fi
  else
    echo '[不可检查] /etc/passwd 不可读或为符号链接。'
  fi

  if [[ -r "$root_shadow" && ! -L "$root_shadow" ]]; then
    empty_pw="$(awk -F: '$2 == "" { print $1 }' "$root_shadow")"
    if [[ -n "$empty_pw" ]]; then
      printf '[警告] 检测到空密码字段账号：%s\n' "$(tr '\n' ' ' <<<"$empty_pw" | sed 's/[[:space:]]*$//')"
    else
      echo '空密码字段账号：未发现'
    fi
  else
    echo '空密码字段账号：[不可检查] 当前权限不足或 shadow 文件不安全。'
  fi

  echo
  echo '关键账号文件权限：'
  _anq_sys_file_mode /etc/passwd '/etc/passwd'
  _anq_sys_file_mode /etc/shadow '/etc/shadow'
  _anq_sys_file_mode /etc/group '/etc/group'
  _anq_sys_file_mode /etc/gshadow '/etc/gshadow'

  echo
  echo 'SSH 有效安全参数：'
  if sshd_bin="$(_anq_sshd_bin 2>/dev/null)" && ssh_cfg="$("$sshd_bin" -T 2>/dev/null)"; then
    for value in permitrootlogin pubkeyauthentication passwordauthentication permitemptypasswords maxauthtries logingracetime; do
      printf '  %s：%s\n' "$value" "$(_anq_sys_sshd_value "$ssh_cfg" "$value" | head -n 1)"
    done
    if [[ "$(_anq_sys_sshd_value "$ssh_cfg" permitemptypasswords)" == yes ]]; then
      echo '  [警告] sshd 允许空密码认证。'
    fi
    if [[ "$(_anq_sys_sshd_value "$ssh_cfg" permitrootlogin)" == yes ]]; then
      echo '  [警告] sshd 允许 root 通过密码或其他已启用方式登录，请核对策略。'
    fi
    if [[ "$(_anq_sys_sshd_value "$ssh_cfg" passwordauthentication)" == yes ]]; then
      echo '  [提示] 全局密码认证已开启；ANQ 会保留普通 SSH 隧道账号密码登录，不能仅凭此项判定为风险。'
    fi
  else
    echo '[不可检查] 无法取得 sshd -T 有效配置。'
  fi

  echo
  echo '最近 24 小时 SSH 认证失败事件（仅计数，不输出来源 IP）：'
  if command -v journalctl >/dev/null 2>&1; then
    journal="$(timeout 8 journalctl -u ssh -u sshd --since '24 hours ago' --no-pager -o cat 2>/dev/null || true)"
    if [[ -n "$journal" ]]; then
      failures="$(grep -Eic 'Failed password|Invalid user|authentication failure|maximum authentication attempts' <<<"$journal" || true)"
      printf '匹配事件数：%s\n' "${failures:-0}"
    else
      echo '日志不可用或最近 24 小时没有可读取的 SSH 日志。'
    fi
  else
    echo 'journalctl 不存在，跳过日志计数。'
  fi

  echo
  echo '注意：这是基础只读检查，不等于完整漏洞扫描；不会自动修改任何配置。'
}
