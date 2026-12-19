#!/usr/bin/env bash
# ANQ read-only firewall inspection. This module never changes firewall state.
# Commands are bounded with timeout where available; missing backends are skipped.

_anq_fw_run() {
  local seconds="$1"; shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$seconds" "$@"
  else
    "$@"
  fi
}

_anq_fw_iptables_audit() {
  local bin="$1" family="$2" output
  if ! command -v "$bin" >/dev/null 2>&1; then
    printf '%s：未安装\n' "$family"
    return 0
  fi
  if ! output="$(_anq_fw_run 8 "$bin-save" -c 2>&1)"; then
    printf '%s：读取失败或超时\n' "$family"
    return 0
  fi
  printf '%s 过滤链策略：\n' "$family"
  awk '
    /^\*filter$/ { in_filter=1; next }
    /^\*/ && $0 != "*filter" { in_filter=0 }
    /^COMMIT$/ { in_filter=0 }
    in_filter && /^:[A-Za-z0-9_-]+[[:space:]]/ { print "  " $0 }
  ' <<<"$output"
  printf '%s 端口/转发相关规则：\n' "$family"
  awk '
    /^\*nat$/ { in_nat=1; next }
    /^\*/ && $0 != "*nat" { in_nat=0 }
    /^COMMIT$/ { in_nat=0 }
    /^-A / && (in_nat || $0 ~ /--dport|--sport|--to-destination|--to-ports|REDIRECT|DNAT|SNAT|MASQUERADE/) {
      print "  " $0
    }
  ' <<<"$output"
}

_anq_fw_nft_audit() {
  local output
  if ! command -v nft >/dev/null 2>&1; then
    echo "nftables：未安装"
    return 0
  fi
  if ! output="$(_anq_fw_run 8 nft -a list ruleset 2>&1)"; then
    echo "nftables：读取失败或超时"
    return 0
  fi
  echo "nftables base chain / hook / policy："
  awk '/^[[:space:]]*chain[[:space:]]/ || /type[[:space:]].*hook/ || /policy[[:space:]]/ {print "  " $0}' <<<"$output"
  echo "nftables 端口 / NAT 相关规则："
  awk '/tcp dport|udp dport|th dport|dnat|snat|redirect|masquerade/ {print "  " $0}' <<<"$output"
}

_anq_fw_listeners() {
  if ! command -v ss >/dev/null 2>&1; then
    echo "缺少 ss（通常由 iproute2 提供），无法读取监听端口。"
    return 0
  fi
  echo "TCP/UDP 监听套接字（只读）："
  _anq_fw_run 8 ss -H -lntup 2>&1 || echo "读取失败或超时"
}

_anq_fw_nat_audit() {
  local found=0 bin output
  for bin in iptables-save ip6tables-save; do
    command -v "$bin" >/dev/null 2>&1 || continue
    if ! output="$(_anq_fw_run 8 "$bin" -c 2>/dev/null)"; then
      printf '%s：读取失败或超时\n' "$bin"
      continue
    fi
    if grep -Eq '^\*nat$' <<<"$output"; then
      printf '%s NAT 规则：\n' "$bin"
      awk '
        /^\*nat$/ { in_nat=1; next }
        /^\*/ && $0 != "*nat" { in_nat=0 }
        /^COMMIT$/ { in_nat=0 }
        in_nat && /^(-A |:)/ { print "  " $0 }
      ' <<<"$output"
      found=1
    fi
  done
  if command -v nft >/dev/null 2>&1; then
    output="$(_anq_fw_run 8 nft -a list ruleset 2>/dev/null || true)"
    if grep -Eq 'dnat|snat|redirect|masquerade' <<<"$output"; then
      echo "nftables NAT 规则："
      awk '/dnat|snat|redirect|masquerade/ {print "  " $0}' <<<"$output"
      found=1
    fi
  fi
  [[ "$found" -eq 1 ]] || echo "未读取到 NAT 规则（不代表上游或其他层没有转发）。"
}

_anq_firewall_rules_audit() {
  echo "========== 防火墙规则只读审计 =========="
  echo "说明：仅读取当前规则；不添加、删除、重载或清空任何规则。"
  _anq_fw_iptables_audit iptables IPv4
  echo
  _anq_fw_iptables_audit ip6tables IPv6
  echo
  _anq_fw_nft_audit
  echo
  echo "提示：iptables 与 nftables 可能由兼容层共同呈现；请勿把重复输出当成两套独立规则。"
}

_anq_firewall_nat_audit() {
  echo "========== NAT / 端口转发只读审计 =========="
  _anq_fw_nat_audit
  echo
  echo "注意：只显示本机可见规则；云厂商安全组、边缘代理和上游 NAT 不在此处。"
}
