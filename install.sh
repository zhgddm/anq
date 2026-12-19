#!/usr/bin/env bash
set -Eeuo pipefail

INSTALL_DIR="${ANQ_INSTALL_DIR:-/opt/anq}"
BIN_DIR="${ANQ_BIN_DIR:-/usr/local/bin}"
LAUNCHER="$BIN_DIR/anq"
SOURCE_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"

if [[ "$EUID" -ne 0 && ( -z "${ANQ_INSTALL_DIR:-}" || -z "${ANQ_BIN_DIR:-}" ) ]]; then
  echo "安装到系统默认目录需要 root；非 root 仅可指定自有的测试/用户目录。" >&2
  exit 1
fi

if [[ ! -d "$SOURCE_DIR/lib" || -L "$SOURCE_DIR/lib" ||
      ! -f "$SOURCE_DIR/menu.sh" || -L "$SOURCE_DIR/menu.sh" ]]; then
  echo "安装源不完整或包含不安全的符号链接：缺少普通 lib/ 或 menu.sh。" >&2
  exit 1
fi

if [[ -L "$INSTALL_DIR" || ( -e "$INSTALL_DIR" && ! -d "$INSTALL_DIR" ) ]]; then
  echo "安装目标不是安全的普通目录，拒绝继续：$INSTALL_DIR" >&2
  exit 1
fi
if [[ -L "$BIN_DIR" || ( -e "$BIN_DIR" && ! -d "$BIN_DIR" ) ]]; then
  echo "命令目录不是安全的普通目录，拒绝继续：$BIN_DIR" >&2
  exit 1
fi
for dir in "$INSTALL_DIR/lib" "$INSTALL_DIR/logs" "$INSTALL_DIR/backups"; do
  if [[ -L "$dir" || ( -e "$dir" && ! -d "$dir" ) ]]; then
    echo "安装子目录不是安全的普通目录，拒绝继续：$dir" >&2
    exit 1
  fi
done
if [[ -L "$INSTALL_DIR/menu.sh" || ( -e "$INSTALL_DIR/menu.sh" && ! -f "$INSTALL_DIR/menu.sh" ) ]]; then
  echo "现有菜单目标不是普通文件或是符号链接，拒绝覆盖：$INSTALL_DIR/menu.sh" >&2
  exit 1
fi
if [[ -L "$LAUNCHER" || ( -e "$LAUNCHER" && ! -f "$LAUNCHER" ) ]]; then
  echo "现有启动命令不是普通文件或是符号链接，拒绝覆盖：$LAUNCHER" >&2
  exit 1
fi

if find "$SOURCE_DIR/lib" -type l -print -quit | grep -q .; then
  echo "安装源 lib/ 中包含符号链接，拒绝继续。" >&2
  exit 1
fi
while IFS= read -r -d '' file; do
  [[ -f "$file" && ! -L "$file" ]] || {
    echo "安装源包含非普通文件，拒绝继续：$file" >&2
    exit 1
  }
done < <(find "$SOURCE_DIR/lib" -type f -print0)
while IFS= read -r -d '' file; do
  rel="${file#"$SOURCE_DIR"/}"
  target="$INSTALL_DIR/$rel"
  if [[ -L "$target" || ( -e "$target" && ! -f "$target" ) ]]; then
    echo "现有模块目标不是普通文件或是符号链接，拒绝覆盖：$target" >&2
    exit 1
  fi
done < <(find "$SOURCE_DIR/lib" -type f -print0)

install -d -m 0755 "$INSTALL_DIR" "$INSTALL_DIR/lib" "$INSTALL_DIR/logs" "$INSTALL_DIR/backups" "$BIN_DIR"
install -m 0755 "$SOURCE_DIR/menu.sh" "$INSTALL_DIR/menu.sh"
while IFS= read -r -d '' file; do
  rel="${file#"$SOURCE_DIR"/}"
  install -D -m 0644 "$file" "$INSTALL_DIR/$rel"
done < <(find "$SOURCE_DIR/lib" -type f -print0)

tmp="$(mktemp "$BIN_DIR/.anq.XXXXXX")"
cleanup() { [[ -n "${tmp:-}" ]] && rm -f -- "$tmp" || true; }
trap cleanup EXIT
printf '#!/usr/bin/env bash\nexec /bin/bash %q "\$@"\n' "$INSTALL_DIR/menu.sh" > "$tmp"
chmod 0755 "$tmp"
mv -fT -- "$tmp" "$LAUNCHER"
tmp=""

echo "ANQ 已安装到 $INSTALL_DIR"
echo "运行命令：$LAUNCHER"
echo "当前版本不会修改 sshd、防火墙或现有隧道服务。"
