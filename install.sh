#!/usr/bin/env bash
set -Eeuo pipefail
INSTALL_DIR="/opt/anq"
SOURCE_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"

if [[ "$EUID" -ne 0 ]]; then
  echo "请使用 sudo bash install.sh 或 root 执行。" >&2
  exit 1
fi
if [[ ! -d "$SOURCE_DIR/lib" || ! -f "$SOURCE_DIR/menu.sh" ]]; then
  echo "安装源不完整：缺少 lib/ 或 menu.sh。" >&2
  exit 1
fi

install -d -m 0755 "$INSTALL_DIR" "$INSTALL_DIR/lib" "$INSTALL_DIR/logs" "$INSTALL_DIR/backups"
install -m 0755 "$SOURCE_DIR/menu.sh" "$INSTALL_DIR/menu.sh"
while IFS= read -r -d '' file; do
  rel="$(printf '%s' "$file" | sed "s#^$SOURCE_DIR/##")"
  install -D -m 0644 "$file" "$INSTALL_DIR/$rel"
done < <(find "$SOURCE_DIR/lib" -type f -print0)

cat > /usr/local/bin/anq <<'EOF'
#!/usr/bin/env bash
exec /bin/bash /opt/anq/menu.sh "$@"
EOF
chmod 0755 /usr/local/bin/anq
echo "ANQ 已安装到 $INSTALL_DIR"
echo "运行命令：anq"
echo "当前版本不会修改 sshd、防火墙或现有隧道服务。"
