#!/usr/bin/env bash
# ANQ read-only Linux platform and dependency inspection.
# This module never installs packages or changes services/configuration.

_ANQ_PLATFORM_OS_RELEASE="${ANQ_OS_RELEASE_FILE:-/etc/os-release}"

_anq_platform_read_os_value() {
  local key="$1" file="$_ANQ_PLATFORM_OS_RELEASE"
  [[ -r "$file" ]] || return 1
  awk -F= -v key="$key" '
    $1 == key {
      value=substr($0, index($0, "=")+1)
      if (value ~ /^".*"$/ || value ~ /^\047.*\047$/) value=substr(value, 2, length(value)-2)
      print value
      exit
    }
  ' "$file"
}

_anq_platform_id() { _anq_platform_read_os_value ID; }
_anq_platform_version() { _anq_platform_read_os_value VERSION_ID; }
_anq_platform_name() { _anq_platform_read_os_value PRETTY_NAME; }

_anq_platform_support_status() {
  local id="$1" version="$2"
  case "$id:$version" in
    debian:12|debian:13|ubuntu:22.04|ubuntu:24.04) printf 'supported';;
    debian:*|ubuntu:*) printf 'unsupported-version';;
    *) printf 'unsupported-distribution';;
  esac
}

_anq_platform_command_status() {
  local label="$1" command_name="$2" required="$3" package="${4:-}"
  if command -v "$command_name" >/dev/null 2>&1; then
    printf '[已安装] %s (%s)\\n' "$label" "$command_name"
  elif [[ "$required" == yes ]]; then
    printf '[缺失-核心] %s (%s)' "$label" "$command_name"
    [[ -z "$package" ]] || printf '；Debian/Ubuntu 软件包：%s' "$package"
    printf '\\n'
  else
    printf '[缺失-可选] %s (%s)' "$label" "$command_name"
    [[ -z "$package" ]] || printf '；Debian/Ubuntu 软件包：%s' "$package"
    printf '\\n'
  fi
}

_anq_platform_audit() {
  local id version name status init_name
  echo '========== ANQ 系统环境检查（只读） =========='
  if ! id="$(_anq_platform_id)" || ! version="$(_anq_platform_version)"; then
    echo '无法安全读取 /etc/os-release。'
    return 1
  fi
  name="$(_anq_platform_name 2>/dev/null || true)"
  status="$(_anq_platform_support_status "$id" "$version")"
  printf '发行版：%s\n' "${name:-$id $version}"
  printf '系统 ID / 版本：%s / %s\n' "$id" "$version"
  printf '架构：%s\n' "$(uname -m 2>/dev/null || echo unknown)"
  case "$status" in
    supported) echo '兼容目标：当前版本属于 ANQ 目标测试范围（不代表已完成真实环境验收）。';;
    unsupported-version) echo '兼容状态：发行版受支持，但版本不在当前目标范围。';;
    *) echo '兼容状态：当前发行版不在目标范围，禁止自动应用系统变更。';;
  esac

  init_name="$(ps -p 1 -o comm= 2>/dev/null | tr -d ' ' || true)"
  printf 'PID 1：%s\n' "${init_name:-unknown}"
  if [[ "$init_name" == systemd ]] && command -v systemctl >/dev/null 2>&1; then
    printf 'systemd：%s\\n' "$(systemctl is-system-running 2>/dev/null || echo unavailable)"
    if command -v systemd-run >/dev/null 2>&1; then
      echo 'systemd-run：已安装（自动回滚调度仍需实际运行环境验证）'
    else
      echo 'systemd-run：缺失（SSH 自动回滚功能不可用）'
    fi
    if systemctl is-active --quiet ssh 2>/dev/null || systemctl is-active --quiet sshd 2>/dev/null; then
      echo 'SSH 服务：active'
    else
      echo 'SSH 服务：未确认 active'
    fi
  else
    echo 'systemd：不可用或未作为 PID 1（SSH 自动回滚功能不可用）'
  fi

  echo
  echo '核心命令：'
  _anq_platform_command_status 'Bash' bash yes bash
  _anq_platform_command_status 'awk' awk yes gawk
  _anq_platform_command_status 'grep' grep yes grep
  _anq_platform_command_status 'find' find yes findutils
  _anq_platform_command_status 'install' install yes coreutils
  _anq_platform_command_status 'flock' flock yes util-linux
  _anq_platform_command_status 'OpenSSH server (sshd)' sshd yes openssh-server
  _anq_platform_command_status 'Python 3' python3 yes python3
  echo
  echo '可选审计命令：'
  _anq_platform_command_status 'iproute2 (ss)' ss no iproute2
  _anq_platform_command_status 'UFW' ufw no ufw
  _anq_platform_command_status 'firewalld' firewall-cmd no firewalld
  _anq_platform_command_status 'nftables' nft no nftables
  _anq_platform_command_status 'iptables' iptables no iptables
  _anq_platform_command_status 'Fail2ban' fail2ban-client no fail2ban
  echo
  echo '说明：本检查只识别发行版、systemd 和命令是否存在；不安装依赖、不启停服务、不修改 SSH/防火墙/隧道配置。'
  echo '缺少核心命令时，相关功能应保持不可用；可选命令缺失只会限制对应审计能力。'
}
