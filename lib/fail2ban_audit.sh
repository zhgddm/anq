#!/usr/bin/env bash
# ANQ read-only Fail2ban inspection. No jail, ban, service or config changes.

_anq_f2b_run() {
  local seconds="$1"; shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$seconds" "$@"
  else
    "$@"
  fi
}

_anq_fail2ban_overview() {
  echo "========== Fail2ban 状态 =========="
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    echo "Fail2ban：未安装（未找到 fail2ban-client）"
    return 0
  fi
  if command -v systemctl >/dev/null 2>&1; then
    if systemctl is-active --quiet fail2ban 2>/dev/null; then
      echo "服务状态：运行中"
    else
      echo "服务状态：未运行或状态未知"
    fi
    systemctl is-enabled fail2ban 2>/dev/null | sed 's/^/开机启动：/' || true
  else
    echo "服务状态：无法通过 systemctl 判断"
  fi
  echo "客户端版本："
  _anq_f2b_run 8 fail2ban-client version 2>&1 || echo "版本读取失败或超时"
  echo "服务端状态："
  _anq_f2b_run 8 fail2ban-client ping 2>&1 || echo "Fail2ban 服务端无响应或读取超时"
}

_anq_fail2ban_jails() {
  local output jail
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    echo "未安装 fail2ban-client。"
    return 0
  fi
  if ! output="$(_anq_f2b_run 8 fail2ban-client status 2>&1)"; then
    printf '%s\n' "$output"
    echo "无法读取 jail 列表。"
    return 0
  fi
  printf '%s\n' "$output"
  while IFS= read -r jail; do
    [[ -n "$jail" ]] || continue
    echo
    printf '%s jail 详情：\n' "$jail"
    _anq_f2b_run 8 fail2ban-client status "$jail" 2>&1 || echo "该 jail 状态读取失败或超时。"
  done < <(awk -F: '/Jail list:/ {sub(/^[[:space:]]*/, "", $2); n=split($2,a,","); for(i=1;i<=n;i++){gsub(/^[[:space:]]+|[[:space:]]+$/, "", a[i]); if(a[i]!="") print a[i]}}' <<<"$output")
}

_anq_fail2ban_config_audit() {
  local f found=0
  echo "========== Fail2ban 配置只读检查 =========="
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    echo "未安装 fail2ban-client。"
    return 0
  fi
  echo "配置文件（仅列出存在的常见覆盖文件）："
  for f in /etc/fail2ban/fail2ban.local /etc/fail2ban/jail.local /etc/fail2ban/fail2ban.d/*.conf /etc/fail2ban/jail.d/*.conf; do
    [[ -f "$f" ]] || continue
    printf '  %s\n' "$f"
    found=1
  done
  [[ "$found" -eq 1 ]] || echo "未发现常见 local/drop-in 文件；默认配置可能仍生效。"
  echo "配置语法检查（fail2ban-client -t）："
  _anq_f2b_run 12 fail2ban-client -t 2>&1 || echo "配置检查失败或超时；此操作未修改配置或重启服务。"
}

