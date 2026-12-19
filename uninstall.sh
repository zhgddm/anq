#!/usr/bin/env bash
set -Eeuo pipefail

INSTALL_DIR="${ANQ_INSTALL_DIR:-/opt/anq}"
BIN_DIR="${ANQ_BIN_DIR:-/usr/local/bin}"
LAUNCHER="$BIN_DIR/anq"

if [[ "$EUID" -ne 0 && ( -z "${ANQ_INSTALL_DIR:-}" || -z "${ANQ_BIN_DIR:-}" ) ]]; then
  echo "卸载系统默认目录需要 root；非 root 仅可指定自有的测试/用户目录。" >&2
  exit 1
fi

for dir in "$INSTALL_DIR" "$BIN_DIR"; do
  if [[ -L "$dir" || ( -e "$dir" && ! -d "$dir" ) ]]; then
    echo "目标不是安全的普通目录，拒绝卸载：$dir" >&2
    exit 1
  fi
done
if [[ -L "$INSTALL_DIR/lib" || ( -e "$INSTALL_DIR/lib" && ! -d "$INSTALL_DIR/lib" ) ]]; then
  echo "模块目录不是安全的普通目录，拒绝卸载：$INSTALL_DIR/lib" >&2
  exit 1
fi

# Prefer the installer's ownership manifest. Legacy installs without one
# retain the conservative fixed-file allowlist; malformed manifests fail closed.
MANIFEST="$INSTALL_DIR/.anq-manifest"
owned_files=()
declare -a manifest_seen=()
if [[ -L "$MANIFEST" || ( -e "$MANIFEST" && ! -f "$MANIFEST" ) ]]; then
  echo "ANQ 安装清单不是普通文件或是符号链接，拒绝卸载。" >&2
  exit 1
fi
if [[ -f "$MANIFEST" ]]; then
  while IFS= read -r rel || [[ -n "$rel" ]]; do
    [[ -n "$rel" && "$rel" != /* && "$rel" != *".."* &&
       "$rel" =~ ^(menu\.sh|lib(/[A-Za-z0-9_.-]+)+)$ ]] || {
      echo "ANQ 安装清单包含非法路径，拒绝卸载：$rel" >&2
      exit 1
    }
    for seen in "${manifest_seen[@]}"; do
      [[ "$seen" != "$rel" ]] || { echo "ANQ 安装清单存在重复路径，拒绝卸载：$rel" >&2; exit 1; }
    done
    manifest_seen+=("$rel")
    target="$INSTALL_DIR/$rel"
    parent="$(dirname -- "$target")"
    while [[ "$parent" == "$INSTALL_DIR/lib" || "$parent" == "$INSTALL_DIR/lib/"* ]]; do
      if [[ -L "$parent" || ( -e "$parent" && ! -d "$parent" ) ]]; then
        echo "清单文件父目录不安全，拒绝卸载：$parent" >&2
        exit 1
      fi
      [[ "$parent" == "$INSTALL_DIR/lib" ]] && break
      parent="$(dirname -- "$parent")"
    done
    owned_files+=("$target")
  done < "$MANIFEST"
else
  owned_files=(
    "$INSTALL_DIR/menu.sh"
    "$INSTALL_DIR/lib/ssh_auth.sh"
    "$INSTALL_DIR/lib/ssh_transaction.sh"
    "$INSTALL_DIR/lib/firewall_audit.sh"
    "$INSTALL_DIR/lib/fail2ban_audit.sh"
  )
fi
owned_files+=("$LAUNCHER")
for file in "${owned_files[@]}"; do
  if [[ -L "$file" || ( -e "$file" && ! -f "$file" ) ]]; then
    echo "发现符号链接或非普通文件，拒绝卸载，未删除任何内容：$file" >&2
    exit 1
  fi
done

echo "将删除以下 ANQ 程序文件（存在时）："
for file in "${owned_files[@]}"; do
  [[ -e "$file" ]] && printf '  %s\n' "$file"
done
echo
echo "将保留 ANQ logs/、backups/、未知文件及其目录；不会删除系统配置、SSH、防火墙、Fail2ban 或隧道服务。"
read -r -p "输入 UNINSTALL ANQ 确认：" answer
[[ "$answer" == "UNINSTALL ANQ" ]] || { echo "已取消，未删除任何内容。"; exit 1; }

for file in "${owned_files[@]}"; do
  [[ -e "$file" ]] && rm -f -- "$file"
done
[[ -f "$MANIFEST" && ! -L "$MANIFEST" ]] && rm -f -- "$MANIFEST"

# Remove only empty application directories; preserve user data and unknown files.
[[ -d "$INSTALL_DIR/lib" && ! -L "$INSTALL_DIR/lib" ]] && rmdir -- "$INSTALL_DIR/lib" 2>/dev/null || true
[[ -d "$INSTALL_DIR" && ! -L "$INSTALL_DIR" ]] && rmdir -- "$INSTALL_DIR" 2>/dev/null || true

echo "ANQ 程序文件已卸载。日志、备份和未知文件均已保留。"
