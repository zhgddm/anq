#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT_DIR/lib/ssh_auth.sh"
source "$ROOT_DIR/lib/firewall_audit.sh"
source "$ROOT_DIR/lib/fail2ban_audit.sh"
source "$ROOT_DIR/lib/platform.sh"
source "$ROOT_DIR/lib/system_audit.sh"

pause() { printf '\n'; read -r -p "按回车返回..." _; }

show_dashboard() {
  local sshd_bin cfg pass pub root_login key_count fail2ban firewall
  echo "========== ANQ VPS 安全管理 =========="
  echo
  if sshd_bin="$(_anq_sshd_bin 2>/dev/null)"; then
    if cfg="$("$sshd_bin" -T 2>/dev/null)"; then
      pass="$(awk '$1=="passwordauthentication"{print $2;exit}' <<<"$cfg")"
      pub="$(awk '$1=="pubkeyauthentication"{print $2;exit}' <<<"$cfg")"
      root_login="$(awk '$1=="permitrootlogin"{print $2;exit}' <<<"$cfg")"
      key_count="$(_anq_count_root_keys)"
      printf '普通账号密码认证：%s（全局有效值）\n' "${pass:-未知}"
      printf 'SSH 密钥登录：%s；root 公钥条目：%s\n' "${pub:-未知}" "$key_count"
      printf 'root 登录策略：%s\n' "${root_login:-未知}"
    else
      echo "SSH 状态：配置检查失败"
    fi
  else
    echo "SSH 状态：未检测到 sshd"
  fi

  if command -v fail2ban-client >/dev/null 2>&1; then
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet fail2ban 2>/dev/null; then
      fail2ban="运行中"
    else
      fail2ban="已安装，未确认运行"
    fi
  else
    fail2ban="未安装"
  fi
  printf 'SSH 防爆破：%s\n' "$fail2ban"

  firewall="$(_anq_firewall_status)"
  printf '防火墙：%s\n' "$firewall"
  echo
  echo "--------------------------------------"
  echo "1. SSH 密钥登录管理"
  echo "2. SSH 防爆破管理"
  echo "3. 防火墙管理"
  echo "4. 系统环境与依赖检查（只读）"
  echo "5. 主机安全基线检查（只读）"
  echo "0. 退出"
}

ssh_menu() {
  local choice
  while true; do
    clear 2>/dev/null || true
    ssh_auth_status_detail
    echo "--------------------------------------"
    echo "1. SSH 认证详细检查（只读）"
    echo "2. root 密钥登录策略预览（只读）"
    echo "3. 导入手机 SSH 公钥"
    echo "4. 应用 root 仅密钥登录策略（带自动回滚）"
    echo "0. 返回上一级"
    read -r -p "请选择: " choice
    case "$choice" in
      1) ssh_auth_audit; pause ;;
      2) ssh_auth_preview; pause ;;
      3) ssh_import_root_key || true; pause ;;
      4) ssh_apply_root_key_policy || true; pause ;;
      0) return ;;
      *) echo "无效选项"; sleep 1 ;;
    esac
  done
}

fail2ban_menu() {
  local choice
  while true; do
    clear 2>/dev/null || true
    _anq_fail2ban_overview
    echo
    echo "1. 查看服务与客户端状态"
    echo "2. 查看已加载 jail 与封禁统计"
    echo "3. 检查配置文件与语法"
    echo "4. 手动封禁 IP（双重确认）"
    echo "5. 手动解封 IP（双重确认）"
    echo "6. 查看 jail 封禁时长/阈值/忽略 IP（只读）"
    echo "7. 预览本地覆盖配置内容（只读）"
    echo "8. 创建配置备份（需完整确认）"
    echo "9. 查看已有配置备份（只读）"
    echo "10. 选择备份并预览恢复内容（只读）"
    echo "11. 恢复备份中的覆盖配置（需确认，失败自动回滚）"
    echo "12. 检查并恢复中断的配置事务"
    echo "13. 检查配置并受控重载 Fail2ban"
    echo "14. Fail2ban 运行状态与异常诊断（只读）"
    echo "说明：1-3、6-7、9-10 只读；4-5 执行封禁/解封；8 创建备份、11 恢复配置、12 中断事务恢复、13 Fail2ban 重载需完整确认；14 只读。"
    echo "0. 返回上一级"
    read -r -p "请选择: " choice
    case "$choice" in
      1) _anq_fail2ban_overview; pause ;;
      2) _anq_fail2ban_jails; pause ;;
      3) _anq_fail2ban_config_audit; pause ;;
      4) _anq_fail2ban_change_ban banip || true; pause ;;
      5) _anq_fail2ban_change_ban unbanip || true; pause ;;
      6) _anq_fail2ban_jail_settings || true; pause ;;
      7) _anq_fail2ban_config_preview || true; pause ;;
      8) _anq_fail2ban_backup_create || true; pause ;;
      9) _anq_fail2ban_backup_list || true; pause ;;
      10) _anq_fail2ban_backup_preview || true; pause ;;
      11) _anq_fail2ban_backup_restore || true; pause ;;
      12) _anq_fail2ban_restore_recover || true; pause ;;
      13) _anq_fail2ban_reload || true; pause ;;
      14) _anq_fail2ban_diagnostics; pause ;;
      0) return ;;
      *) echo "无效选项"; sleep 1 ;;
    esac
  done
}

firewall_menu() {
  local choice
  while true; do
    clear 2>/dev/null || true
    echo "========== 防火墙管理 =========="
    echo "综合状态：$(_anq_firewall_status)"
    echo
    _anq_firewall_components
    echo
    echo "1. 防火墙规则审计（IPv4/IPv6、链策略）"
    echo "2. 本机 TCP/UDP 监听端口"
    echo "3. NAT / 端口转发规则"
    echo "4. 监听端口清单与重复端口提示"
    echo "安全说明：以上功能只读，不会启停服务、添加/删除规则或清空规则。"
    echo "0. 返回上一级"
    read -r -p "请选择: " choice
    case "$choice" in
      1) _anq_firewall_rules_audit; pause ;;
      2) _anq_fw_listeners; pause ;;
      3) _anq_firewall_nat_audit; pause ;;
      4) _anq_fw_port_inventory; pause ;;
      0) return ;;
      *) echo "无效选项"; sleep 1 ;;
    esac
  done
}

while true; do
  clear 2>/dev/null || true
  show_dashboard
  read -r -p "请选择: " choice
  case "$choice" in
    1) ssh_menu ;;
    2) fail2ban_menu ;;
    3) firewall_menu ;;
    4) _anq_platform_audit; pause ;;
    5) _anq_system_security_audit; pause ;;
    0|q|Q) exit 0 ;;
    *) echo "无效选项"; sleep 1 ;;
  esac
done
