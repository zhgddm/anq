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

declare -a source_files=()
declare -a target_files=()
while IFS= read -r -d '' file; do
  [[ -f "$file" && ! -L "$file" ]] || {
    echo "安装源包含非普通文件，拒绝继续：$file" >&2
    exit 1
  }
  rel="${file#"$SOURCE_DIR"/}"
  target="$INSTALL_DIR/$rel"
  parent="$(dirname -- "$target")"
  while [[ "$parent" == "$INSTALL_DIR/lib" || "$parent" == "$INSTALL_DIR/lib/"* ]]; do
    if [[ -L "$parent" || ( -e "$parent" && ! -d "$parent" ) ]]; then
      echo "现有模块父目录不是安全的普通目录或是符号链接，拒绝继续：$parent" >&2
      exit 1
    fi
    [[ "$parent" == "$INSTALL_DIR/lib" ]] && break
    parent="$(dirname -- "$parent")"
  done
  if [[ -L "$target" || ( -e "$target" && ! -f "$target" ) ]]; then
    echo "现有模块目标不是普通文件或是符号链接，拒绝覆盖：$target" >&2
    exit 1
  fi
  source_files+=("$file")
  target_files+=("$target")
done < <(find "$SOURCE_DIR/lib" -type f -print0)

MANIFEST="$INSTALL_DIR/.anq-manifest"
declare -a stale_targets=()
declare -a manifest_seen=()
if [[ -L "$MANIFEST" || ( -e "$MANIFEST" && ! -f "$MANIFEST" ) ]]; then
  echo "ANQ 安装清单不是普通文件或是符号链接，拒绝升级：$MANIFEST" >&2
  exit 1
fi
if [[ -f "$MANIFEST" ]]; then
  while IFS= read -r rel || [[ -n "$rel" ]]; do
    [[ -n "$rel" && "$rel" != /* && "$rel" != *".."* &&
       "$rel" =~ ^(menu\.sh|lib(/[A-Za-z0-9_.-]+)+)$ ]] || {
      echo "ANQ 安装清单包含非法路径，拒绝清理或升级：$rel" >&2
      exit 1
    }
    for seen in "${manifest_seen[@]}"; do
      [[ "$seen" != "$rel" ]] || { echo "ANQ 安装清单存在重复路径，拒绝升级：$rel" >&2; exit 1; }
    done
    manifest_seen+=("$rel")
    target="$INSTALL_DIR/$rel"
    parent="$(dirname -- "$target")"
    while [[ "$parent" == "$INSTALL_DIR/lib" || "$parent" == "$INSTALL_DIR/lib/"* ]]; do
      if [[ -L "$parent" || ( -e "$parent" && ! -d "$parent" ) ]]; then
        echo "清单登记文件的父目录不安全，拒绝升级：$parent" >&2
        exit 1
      fi
      [[ "$parent" == "$INSTALL_DIR/lib" ]] && break
      parent="$(dirname -- "$parent")"
    done
    if [[ -L "$target" || ( -e "$target" && ! -f "$target" ) ]]; then
      echo "清单登记的旧文件不是普通文件，拒绝升级：$target" >&2
      exit 1
    fi
    keep=0
    for current in "${target_files[@]}"; do [[ "$current" == "$target" ]] && keep=1; done
    [[ "$target" == "$INSTALL_DIR/menu.sh" ]] && keep=1
    [[ "$keep" == 1 ]] || stale_targets+=("$target")
  done < "$MANIFEST"
fi

# Pre-create required directories only after all source/destination validation.
install -d -m 0755 "$INSTALL_DIR" "$INSTALL_DIR/lib" "$INSTALL_DIR/logs" "$INSTALL_DIR/backups" "$BIN_DIR"
txn="$(mktemp -d "$INSTALL_DIR/.anq-install.XXXXXX")"
chmod 0700 "$txn"
mkdir -m 0700 "$txn/previous"
declare -a managed_targets=("$INSTALL_DIR/menu.sh" "${target_files[@]}" "${stale_targets[@]}" "$LAUNCHER" "$MANIFEST")
declare -a existed=()

# Snapshot every destination before the first live replacement.
for i in "${!managed_targets[@]}"; do
  target="${managed_targets[$i]}"
  if [[ -L "$target" || ( -e "$target" && ! -f "$target" ) ]]; then
    echo "目标在安装期间变为不安全对象，拒绝继续：$target" >&2
    rm -rf -- "$txn"
    exit 1
  fi
  if [[ -f "$target" ]]; then
    if ! cp -a -- "$target" "$txn/previous/$i"; then
      echo "备份现有文件失败，尚未替换任何安装文件：$target" >&2
      rm -rf -- "$txn"
      exit 1
    fi
    existed[$i]=1
  else
    existed[$i]=0
  fi
done

committing=0
rollback_install() {
  local rc=$? i target tmp
  trap - EXIT
  local rollback_failed=0
  if [[ "$committing" == 1 ]]; then
    echo "安装未完成，正在恢复原有文件..." >&2
    for ((i=${#managed_targets[@]}-1; i>=0; i--)); do
      target="${managed_targets[$i]}"
      if [[ "${existed[$i]}" == 1 ]]; then
        tmp="$(mktemp "$(dirname -- "$target")/.anq-restore.XXXXXX")" || {
          echo "无法创建回滚临时文件：$target" >&2; rollback_failed=1; continue;
        }
        if cp -a -- "$txn/previous/$i" "$tmp" && mv -fT -- "$tmp" "$target"; then
          :
        else
          rm -f -- "$tmp"
          echo "回滚失败，原文件快照保留在：$txn/previous/$i" >&2
          rollback_failed=1
        fi
      else
        rm -f -- "$target" || { echo "无法删除本次新建文件：$target" >&2; rollback_failed=1; }
      fi
    done
  fi
  if [[ "$rollback_failed" == 1 ]]; then
    echo "回滚未能完整验证；请保留并人工检查事务快照：$txn" >&2
  else
    rm -rf -- "$txn"
  fi
  exit "$rc"
}
trap rollback_install EXIT

# Prepare complete new payload away from live paths.
mkdir -p "$txn/payload/lib"
install -m 0755 "$SOURCE_DIR/menu.sh" "$txn/payload/menu.sh"
for i in "${!source_files[@]}"; do
  rel="${source_files[$i]#"$SOURCE_DIR"/lib/}"
  install -D -m 0644 "${source_files[$i]}" "$txn/payload/lib/$rel"
done
printf '#!/usr/bin/env bash\nexec /bin/bash %q "\$@"\n' "$INSTALL_DIR/menu.sh" > "$txn/payload/anq"
chmod 0755 "$txn/payload/anq"

# All snapshots and payload files are ready; begin atomic per-file publication.
committing=1
publish_file() {
  local source="$1" target="$2" mode="$3" tmp
  install -d -m 0755 "$(dirname -- "$target")"
  tmp="$(mktemp "$(dirname -- "$target")/.anq-new.XXXXXX")"
  if ! install -m "$mode" "$source" "$tmp"; then
    rm -f -- "$tmp"
    return 1
  fi
  mv -fT -- "$tmp" "$target"
}
publish_file "$txn/payload/menu.sh" "$INSTALL_DIR/menu.sh" 0755
for i in "${!source_files[@]}"; do
  publish_file "$txn/payload/lib/${target_files[$i]#"$INSTALL_DIR/lib/"}" "${target_files[$i]}" 0644
done
publish_file "$txn/payload/anq" "$LAUNCHER" 0755
for target in "${stale_targets[@]}"; do
  rm -f -- "$target"
done
{
  printf '%s\n' "menu.sh"
  for target in "${target_files[@]}"; do
    printf '%s\n' "${target#"$INSTALL_DIR"/}"
  done
} > "$txn/payload/manifest"
chmod 0644 "$txn/payload/manifest"
publish_file "$txn/payload/manifest" "$MANIFEST" 0644
committing=0
trap - EXIT
rm -rf -- "$txn"

echo "ANQ 已安装到 $INSTALL_DIR"
echo "运行命令：$LAUNCHER"
echo "当前版本不会修改 sshd、防火墙或现有隧道服务。"
