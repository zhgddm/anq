#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
source "$ROOT_DIR/lib/firewall_audit.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
export PATH="$work/bin:$PATH"

cat > "$work/bin/iptables-save" <<'SH'
#!/usr/bin/env bash
cat <<'RULES'
*filter
:INPUT DROP [0:0]
:FORWARD ACCEPT [0:0]
:OUTPUT ACCEPT [0:0]
-A INPUT -p tcp --dport 22 -j ACCEPT
COMMIT
*nat
:PREROUTING ACCEPT [0:0]
-A PREROUTING -p tcp --dport 80 -j REDIRECT --to-ports 8080
COMMIT
RULES
SH
cat > "$work/bin/ip6tables-save" <<'SH'
#!/usr/bin/env bash
cat <<'RULES'
*filter
:INPUT ACCEPT [0:0]
:FORWARD ACCEPT [0:0]
:OUTPUT ACCEPT [0:0]
COMMIT
*nat
:PREROUTING ACCEPT [0:0]
-A PREROUTING -p udp --dport 53 -j DNAT --to-destination [2001:db8::1]:5353
COMMIT
RULES
SH
cat > "$work/bin/nft" <<'SH'
#!/usr/bin/env bash
cat <<'RULES'
table inet filter {
 chain input {
  type filter hook input priority filter; policy drop;
  tcp dport 22 accept
 }
}
table ip nat {
 chain prerouting {
  type nat hook prerouting priority dstnat; policy accept;
  tcp dport 443 dnat to 127.0.0.1:8443
 }
}
RULES
SH
cat > "$work/bin/ss" <<'SH'
#!/usr/bin/env bash
printf '%s\n' \
  'tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:((sshd,pid=1,fd=3))' \
  'tcp LISTEN 0 128 127.0.0.1:443 0.0.0.0:* users:((haproxy,pid=2,fd=4))' \
  'tcp LISTEN 0 128 0.0.0.0:443 0.0.0.0:* users:((nginx,pid=3,fd=5))' \
  'udp UNCONN 0 0 0.0.0.0:53 0.0.0.0:* users:((dns,pid=4,fd=6))'
SH
chmod +x "$work/bin/"*

out="$(_anq_fw_iptables_audit iptables IPv4)"
grep -Fq ':INPUT DROP' <<<"$out" || { echo "FAIL: IPv4 DROP policy missing" >&2; exit 1; }
grep -Fq -- '--dport 80' <<<"$out" || { echo "FAIL: IPv4 redirect rule missing" >&2; exit 1; }

out="$(_anq_fw_iptables_audit ip6tables IPv6)"
grep -Fq -- '--dport 53' <<<"$out" || { echo "FAIL: IPv6 DNAT rule missing" >&2; exit 1; }

out="$(_anq_fw_nft_audit)"
grep -Fq 'policy drop' <<<"$out" || { echo "FAIL: nftables base chain policy missing" >&2; exit 1; }
grep -Fq 'dnat to 127.0.0.1:8443' <<<"$out" || { echo "FAIL: nftables DNAT rule missing" >&2; exit 1; }

out="$(_anq_fw_nat_audit)"
grep -Fq 'iptables-save NAT 规则' <<<"$out" || { echo "FAIL: IPv4 NAT section missing" >&2; exit 1; }
grep -Fq 'ip6tables-save NAT 规则' <<<"$out" || { echo "FAIL: IPv6 NAT section missing" >&2; exit 1; }

out="$(_anq_fw_listeners)"
grep -Fq '0.0.0.0:22' <<<"$out" || { echo "FAIL: listening socket missing" >&2; exit 1; }

out="$(_anq_fw_port_inventory)"
grep -Fq 'tcp/443：发现 2 条监听记录' <<<"$out" || { echo "FAIL: duplicate TCP port hint missing" >&2; exit 1; }
grep -Fq 'udp/53' <<<"$out" || { echo "FAIL: UDP listener missing from inventory" >&2; exit 1; }
grep -Fq '需核对绑定地址' <<<"$out" || { echo "FAIL: duplicate port caution missing" >&2; exit 1; }

echo "PASS: read-only firewall audit parses IPv4/IPv6 filter and NAT rules, nftables, listeners and duplicate-port hints"
