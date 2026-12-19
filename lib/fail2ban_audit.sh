#!/usr/bin/env bash
# ANQ Fail2ban inspection and guarded local override backup/restore operations.

_anq_f2b_run() {
  local seconds="$1"; shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$seconds" "$@"
  else
    "$@"
  fi
}


_anq_fail2ban_diagnostics() {
  local status jail detail logs active=unknown ping=failed count=0 bad=0 matches
  local -a jails=()
  echo "========== Fail2ban 运行诊断（只读） =========="
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    echo "异常：未找到 fail2ban-client。"
    return 0
  fi
  if command -v systemctl >/dev/null 2>&1; then
    if systemctl is-active --quiet fail2ban; then active=active; else active=inactive; fi
    echo "systemd 服务状态：$active"
    [[ "$active" == active ]] || { echo "诊断提示：Fail2ban 服务未处于 active。"; bad=1; }
  else
    echo "systemd 状态：无法检查（systemctl 不存在）"
  fi
  if _anq_f2b_run 8 fail2ban-client ping >/dev/null 2>&1; then ping=ok; fi
  echo "Fail2ban 客户端连接：$ping"
  [[ "$ping" == ok ]] || { echo "诊断提示：客户端无法连接守护进程。"; bad=1; }
  if ! status="$(_anq_f2b_run 8 fail2ban-client status 2>&1)"; then
    printf '%s\n' "$status"
    echo "诊断结论：无法读取全局状态；停止 jail 级诊断。"
    return 0
  fi
  mapfile -t jails < <(awk -F: '/Jail list:/ {sub(/^[[:space:]]*/, "", $2); n=split($2,a,","); for(i=1;i<=n;i++){gsub(/^[[:space:]]+|[[:space:]]+$/, "", a[i]); if(a[i]!="") print a[i]}}' <<<"$status")
  count="${#jails[@]}"
  echo "当前加载 jail 数量：$count"
  (("$count" > 0)) || { echo "诊断提示：当前没有加载任何 jail。"; bad=1; }
  for jail in "${jails[@]}"; do
    echo "--- $jail ---"
    if ! detail="$(_anq_f2b_run 8 fail2ban-client status "$jail" 2>&1)"; then
      echo "异常：无法读取该 jail 状态。"
      bad=1
      continue
    fi
    printf '%s\n' "$detail" | awk '/Currently failed:|Total failed:|Currently banned:/ {print}'
    grep -q 'Currently banned:' <<<"$detail" || echo "提示：未返回 Currently banned 字段。"
    grep -q 'Banned IP list:' <<<"$detail" || echo "提示：未返回 Banned IP list 字段，不能据此判断封禁列表为空。"
  done
  if command -v journalctl >/dev/null 2>&1; then
    echo "最近 Fail2ban 日志中的 warning/error/failed（最多 20 行）："
    logs="$(_anq_f2b_run 8 journalctl -u fail2ban -n 80 --no-pager 2>&1)" || logs=""
    if [[ -n "$logs" ]]; then
      matches="$(grep -Ei 'warning|error|failed|traceback|exception' <<<"$logs" | tail -n 20 || true)"
      [[ -n "$matches" ]] && printf '%s\n' "$matches" || echo "未发现匹配关键字的近期日志。"
    else
      echo "日志读取失败或没有日志输出。"
    fi
  else
    echo "journalctl 不存在，跳过日志诊断。"
  fi
  if ((bad)); then
    echo "诊断结果：发现需要人工核查的异常/不完整状态。"
  else
    echo "诊断结果：基础服务与 jail 状态未发现明显异常；这不等于防护规则一定有效。"
  fi
  echo "本功能只读，不封禁/解封 IP、不修改配置、不 reload/restart 服务。"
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


_anq_fail2ban_config_preview() {
  local root="${ANQ_F2B_CONFIG_ROOT:-/etc/fail2ban}" f size lines found=0
  local -a files=()
  echo "========== Fail2ban 本地覆盖配置预览（只读） =========="
  echo "仅展示 local 与 drop-in 文件；不代表合并后的最终生效配置。"
  echo "注意：配置内容可能包含 IP、路径或自定义命令，请勿公开分享完整输出。"
  if [[ ! -d "$root" || -L "$root" ]]; then
    echo "配置目录不存在或为符号链接，拒绝读取：$root"
    return 0
  fi
  for f in "$root/fail2ban.local" "$root/jail.local" "$root"/fail2ban.d/*.conf "$root"/jail.d/*.conf; do
    [[ -e "$f" || -L "$f" ]] || continue
    files+=("$f")
  done
  if [[ "${#files[@]}" -eq 0 ]]; then
    echo "未发现常见 local/drop-in 覆盖文件。"
    return 0
  fi
  for f in "${files[@]}"; do
    echo
    printf '%s\n' "--- $f ---"
    if [[ -L "$f" || ! -f "$f" ]]; then
      echo "[跳过] 符号链接或非普通文件。"
      continue
    fi
    size="$(wc -c < "$f" 2>/dev/null)" || {
      echo "[跳过] 无法读取文件大小。"
      continue
    }
    if [[ ! "$size" =~ ^[0-9]+$ ]] || (( size > 262144 )); then
      echo "[跳过] 文件大小异常或超过 256 KiB 预览上限。"
      continue
    fi
    lines="$(wc -l < "$f" 2>/dev/null)" || lines=0
    sed -n '1,300p' "$f" || {
      echo "[读取失败]"
      continue
    }
    if (( lines > 300 )); then
      echo "[提示] 文件超过 300 行，仅显示前 300 行。"
    fi
    found=1
  done
  [[ "$found" -eq 1 ]] || echo "没有可安全预览的普通配置文件。"
  echo
  echo "预览不会修改文件、重载服务或推断配置优先级。"
}

_anq_fail2ban_backup_list() {
  local dir="${ANQ_F2B_BACKUP_DIR:-/var/backups/anq/fail2ban}" f size stamp digest count=0
  echo "========== ANQ Fail2ban 配置备份 =========="
  if [[ -L "$dir" || ( -e "$dir" && ! -d "$dir" ) ]]; then
    echo "备份目录不是安全的普通目录，拒绝读取：$dir"
    return 1
  fi
  [[ -d "$dir" ]] || { echo "尚无备份目录。"; return 0; }
  for f in "$dir"/fail2ban-*.tar.gz; do
    [[ -e "$f" || -L "$f" ]] || continue
    if [[ -L "$f" || ! -f "$f" ]]; then
      printf '[跳过] 非普通备份文件：%s\n' "$f"
      continue
    fi
    size="$(wc -c < "$f" 2>/dev/null)" || size="未知"
    stamp="$(date -r "$f" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '时间未知')"
    if tar -tzf "$f" >/dev/null 2>&1; then
      echo "归档完整性：通过（可读取目录）"
    else
      echo "归档完整性：失败（文件可能损坏或格式不正确）"
    fi
    if command -v sha256sum >/dev/null 2>&1; then
      digest="$(sha256sum "$f" 2>/dev/null | awk '{print $1}')"
      printf 'SHA-256：%s\n' "${digest:-读取失败}"
    fi
    printf '%s | %s bytes | %s\n' "$f" "$size" "$stamp"
    count=$((count + 1))
  done
  [[ "$count" -gt 0 ]] || echo "备份目录中没有可识别的备份文件。"
}

_anq_f2b_backup_validate_archive() {
  local archive="$1" expected_root="$2" entry listing type seen=0 duplicates
  [[ -f "$archive" && ! -L "$archive" ]] || {
    echo "备份文件不是普通文件或是符号链接，拒绝读取。"
    return 1
  }
  tar -tzf "$archive" >/dev/null 2>&1 || {
    echo "归档损坏或不是有效 gzip tar 文件。"
    return 1
  }
  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    [[ "$entry" != /* ]] || {
      echo "归档包含绝对路径，拒绝使用。"
      return 1
    }
    case "/$entry/" in
      */../*) echo "归档包含路径穿越条目，拒绝使用。"; return 1 ;;
    esac
    [[ "$entry" == "$expected_root" || "$entry" == "$expected_root/"* ]] || {
      echo "归档包含预期配置目录之外的条目，拒绝使用：$entry"
      return 1
    }
    seen=1
  done < <(tar -tzf "$archive")
  [[ "$seen" -eq 1 ]] || {
    echo "归档为空，拒绝使用。"
    return 1
  }
  duplicates="$(tar -tzf "$archive" | sort | uniq -d)" || return 1
  [[ -z "$duplicates" ]] || {
    echo "归档包含重复路径条目，拒绝使用：$duplicates"
    return 1
  }
  listing="$(tar -tvzf "$archive" 2>/dev/null)" || {
    echo "无法读取归档成员类型。"
    return 1
  }
  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    type="${entry:0:1}"
    case "$type" in
      -|d) ;;
      *) echo "归档包含符号链接、硬链接或特殊文件，拒绝使用。"; return 1 ;;
    esac
  done <<<"$listing"
}

_anq_f2b_backup_is_override() {
  local path="$1" root="$2"
  case "$path" in
    "$root/fail2ban.local"|"$root/jail.local"|"$root"/fail2ban.d/*.conf|"$root"/jail.d/*.conf)
      return 0 ;;
    *) return 1 ;;
  esac
}

_anq_fail2ban_backup_preview() {
  local dir="${ANQ_F2B_BACKUP_DIR:-/var/backups/anq/fail2ban}"
  local root="${ANQ_F2B_CONFIG_ROOT:-/etc/fail2ban}"
  local expected_root archive name choice entry count=0
  echo "========== Fail2ban 备份恢复预览 =========="
  if [[ -L "$dir" || ! -d "$dir" || -L "$root" ]]; then
    echo "备份目录或配置目录不安全，拒绝继续。"
    return 1
  fi
  expected_root="$(basename "$root")"
  echo "可用备份："
  for archive in "$dir"/fail2ban-*.tar.gz; do
    [[ -e "$archive" || -L "$archive" ]] || continue
    if [[ -L "$archive" || ! -f "$archive" ]]; then
      echo "[跳过] 非普通文件：$(basename "$archive")"
      continue
    fi
    name="$(basename "$archive")"
    printf '%s\n' "$name"
    count=$((count + 1))
  done
  [[ "$count" -gt 0 ]] || { echo "没有可用备份。"; return 0; }
  read -r -p "输入备份文件名（只输入文件名，不含路径）: " choice
  [[ "$choice" =~ ^fail2ban-[0-9]{8}-[0-9]{6}\.tar\.gz$ ]] || {
    echo "备份文件名格式不正确。"
    return 1
  }
  archive="$dir/$choice"
  [[ -f "$archive" && ! -L "$archive" ]] || {
    echo "指定备份不存在或不是普通文件。"
    return 1
  }
  _anq_f2b_backup_validate_archive "$archive" "$expected_root" || return 1
  echo "归档路径与成员类型检查：通过"
  echo "计划恢复的本地覆盖文件（只读预览，不解压）："
  count=0
  while IFS= read -r entry; do
    if _anq_f2b_backup_is_override "$entry" "$expected_root"; then
      printf '  %s\n' "$entry"
      count=$((count + 1))
    fi
  done < <(tar -tzf "$archive")
  [[ "$count" -gt 0 ]] || echo "该备份没有可恢复的 local/drop-in 覆盖文件。"
  echo "当前配置目录：$root"
  echo "恢复范围将仅限 fail2ban.local、jail.local、fail2ban.d/*.conf、jail.d/*.conf；默认配置和其他目录不覆盖。"
  echo "此功能目前只做安全检查和覆盖范围预览，不会写入配置或重载服务。"
}

_anq_f2b_require_root() {
  [[ "${EUID:-$(id -u)}" -eq 0 ]]
}

_anq_f2b_restore_recover_txn() {
  local root="$1" txn="$2" line kind rel target parent tmp i failed=0
  local -a records=()
  [[ -d "$root" && ! -L "$root" && -d "$txn" && ! -L "$txn" ]] || return 1
  [[ -f "$txn/journal" && ! -L "$txn/journal" ]] || return 1
  mapfile -t records < "$txn/journal"
  for ((i=${#records[@]}-1; i>=0; i--)); do
    line="${records[$i]}"
    kind="${line%%|*}"; rel="${line#*|}"
    [[ "$rel" =~ ^(fail2ban\.local|jail\.local|fail2ban\.d/[A-Za-z0-9_.-]+\.conf|jail\.d/[A-Za-z0-9_.-]+\.conf)$ ]] || { failed=1; continue; }
    target="$root/$rel"; parent="$(dirname "$target")"
    [[ -d "$parent" && ! -L "$parent" ]] || { failed=1; continue; }
    if [[ "$kind" == EXIST ]]; then
      [[ -f "$txn/previous/$rel" && ! -L "$txn/previous/$rel" ]] || { failed=1; continue; }
      [[ ! -L "$target" && ( ! -e "$target" || -f "$target" ) ]] || { failed=1; continue; }
      tmp="$(mktemp "$parent/.anq-recover.XXXXXX")" || { failed=1; continue; }
      cp -a -- "$txn/previous/$rel" "$tmp" && mv -fT -- "$tmp" "$target" || { rm -f -- "$tmp"; failed=1; }
    elif [[ "$kind" == NEW ]]; then
      if [[ -L "$target" || ( -e "$target" && ! -f "$target" ) ]]; then failed=1
      elif [[ -e "$target" ]]; then rm -f -- "$target" || failed=1
      fi
    else failed=1
    fi
  done
  if [[ "$failed" -eq 0 ]] && _anq_f2b_run 15 fail2ban-client -t; then
    rm -rf -- "$txn"
    echo "中断事务已恢复到原配置，语法检查通过。"
    return 0
  fi
  echo "事务恢复未完成，快照与日志保留在：$txn"
  return 1
}

_anq_fail2ban_restore_recover() (
  local root="${ANQ_F2B_CONFIG_ROOT:-/etc/fail2ban}" dir="${ANQ_F2B_BACKUP_DIR:-/var/backups/anq/fail2ban}"
  local txn choice confirm lock_fd
  [[ "${EUID:-$(id -u)}" -eq 0 && -d "$root" && ! -L "$root" && -d "$dir" && ! -L "$dir" ]] || return 1
  command -v flock >/dev/null 2>&1 || { echo "缺少 flock。"; return 1; }
  [[ ! -L "$dir/.restore.lock" ]] || return 1
  exec {lock_fd}>"$dir/.restore.lock" || return 1
  flock -n "$lock_fd" || { echo "另一个恢复事务正在运行。"; return 1; }
  local -a pending=()
  shopt -s nullglob
  for txn in "$dir"/.restore.*; do
    [[ -d "$txn" && ! -L "$txn" && -f "$txn/journal" && ! -L "$txn/journal" ]] && pending+=("$txn")
  done
  shopt -u nullglob
  ( ( ${#pending[@]} > 0 ) ) || { echo "没有发现带日志的中断事务。"; return 0; }
  printf '发现未完成事务：\n'
  for txn in "${pending[@]}"; do printf '  %s\n' "$(basename "$txn")"; done
  read -r -p "输入事务目录名（留空取消）: " choice
  [[ "$choice" =~ ^\.restore\.[A-Za-z0-9]+$ ]] || return 1
  txn="$dir/$choice"
  [[ -d "$txn" && ! -L "$txn" && -f "$txn/journal" && ! -L "$txn/journal" ]] || return 1
  read -r -p "输入 RECOVER FAIL2BAN 确认回滚原配置: " confirm
  [[ "$confirm" == "RECOVER FAIL2BAN" ]] || return 1
  _anq_f2b_restore_recover_txn "$root" "$txn"
)


_anq_fail2ban_reload() (
  local root="${ANQ_F2B_CONFIG_ROOT:-/etc/fail2ban}" dir="${ANQ_F2B_BACKUP_DIR:-/var/backups/anq/fail2ban}" status jail_list confirm file lock_fd output after reload_rc
  local -a config_files=()
  echo "========== Fail2ban 受控重载 =========="
  _anq_f2b_require_root || { echo "重载必须由 root 执行。"; return 1; }
  command -v fail2ban-client >/dev/null 2>&1 || { echo "未找到 fail2ban-client。"; return 1; }
  command -v systemctl >/dev/null 2>&1 || { echo "未找到 systemctl，无法确认服务状态，拒绝重载。"; return 1; }
  [[ -d "$root" && ! -L "$root" && -d "$dir" && ! -L "$dir" ]] || { echo "配置目录或备份目录不存在/不安全。"; return 1; }
  systemctl is-active --quiet fail2ban || { echo "Fail2ban 服务当前未运行，拒绝执行 reload。"; return 1; }
  _anq_f2b_run 8 fail2ban-client ping >/dev/null 2>&1 || { echo "Fail2ban 服务端无响应，拒绝重载。"; return 1; }
  status="$(_anq_f2b_run 8 fail2ban-client status 2>&1)" || { echo "$status"; echo "无法读取当前运行状态。"; return 1; }
  jail_list="$(awk -F: '/Jail list:/ {sub(/^[[:space:]]*/, "", $2); print $2; found=1} END {if (!found) exit 1}' <<<"$status")" || {
    echo "无法解析当前运行 jail 列表，拒绝重载。"
    return 1
  }
  echo "当前运行中的 jail：${jail_list:-（空）}"
  echo "磁盘覆盖配置文件（不代表完整生效配置）："
  shopt -s nullglob
  for file in "$root"/fail2ban.local "$root"/jail.local "$root"/fail2ban.d/*.conf "$root"/jail.d/*.conf; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    config_files+=("$file")
  done
  shopt -u nullglob
  if (("${#config_files[@]}" == 0)); then
    echo "  未发现常见 local/drop-in 覆盖文件。"
  else
    for file in "${config_files[@]}"; do
      if command -v sha256sum >/dev/null 2>&1; then
        sha256sum -- "$file"
      else
        printf '  %s\n' "$file"
      fi
    done
  fi
  echo "检查磁盘配置语法（fail2ban-client -t）："
  output="$(_anq_f2b_run 15 fail2ban-client -t 2>&1)" || {
    printf '%s\n' "$output"
    echo "语法检查失败或超时，未执行 reload。"
    return 1
  }
  printf '%s\n' "$output"
  echo "注意：Fail2ban 不提供通用的完整内存配置 diff；上面展示的是当前运行 jail 与磁盘覆盖文件清单/指纹，不是逐项配置差异。"
  echo "reload 会让 Fail2ban 重新读取配置，可能新增/移除 jail 或更新过滤器与动作；不会修改 ANQ 文件，也不会自动重启系统服务。"
  read -r -p "输入 RELOAD FAIL2BAN 确认重载: " confirm
  [[ "$confirm" == "RELOAD FAIL2BAN" ]] || { echo "确认不匹配，未执行 reload。"; return 1; }
  command -v flock >/dev/null 2>&1 || { echo "缺少 flock，拒绝重载。"; return 1; }
  [[ ! -L "$dir/.restore.lock" ]] || { echo "锁文件是符号链接，拒绝操作。"; return 1; }
  exec {lock_fd}>"$dir/.restore.lock" || return 1
  flock -n "$lock_fd" || { echo "另一个 ANQ Fail2ban 变更事务正在运行。"; return 1; }
  systemctl is-active --quiet fail2ban || { echo "确认期间服务状态发生变化，取消重载。"; return 1; }
  if _anq_f2b_run 30 fail2ban-client reload; then
    reload_rc=0
  else
    reload_rc=$?
  fi
  if ((reload_rc != 0)); then
    echo "Fail2ban reload 命令失败（退出码 $reload_rc）；未自动重启服务或修改配置。"
    return 1
  fi
  _anq_f2b_run 8 fail2ban-client ping >/dev/null 2>&1 || {
    echo "警告：reload 后服务端 ping 失败；未自动重启服务，请检查日志。"
    return 1
  }
  after="$(_anq_f2b_run 8 fail2ban-client status 2>&1)" || {
    echo "警告：reload 后无法读取服务状态；未自动重启服务。"
    return 1
  }
  echo "reload 命令完成。重载后状态："
  printf '%s\n' "$after"
  echo "请核对 jail 列表、封禁动作与日志；ANQ 未自动重启 Fail2ban。"
)

_anq_fail2ban_backup_restore() (
  local root="${ANQ_F2B_CONFIG_ROOT:-/etc/fail2ban}"
  local dir="${ANQ_F2B_BACKUP_DIR:-/var/backups/anq/fail2ban}"
  local expected_root choice archive txn stage previous local_archive
  local entry rel src target parent tmp mode uid gid confirm lock_fd journal
  local count=0 failed=0 rollback_failed=0
  local -a restore_files=() applied=() created_dirs=()
  echo "========== Fail2ban 配置恢复 =========="
  _anq_f2b_require_root || {
    echo "恢复配置必须由 root 执行。"
    return 1
  }
  command -v fail2ban-client >/dev/null 2>&1 || {
    echo "未找到 fail2ban-client，拒绝恢复。"
    return 1
  }
  [[ -d "$root" && ! -L "$root" && -d "$dir" && ! -L "$dir" ]] || {
    echo "配置目录或备份目录不存在/不安全，拒绝恢复。"
    return 1
  }
  command -v flock >/dev/null 2>&1 || { echo "缺少 flock，拒绝恢复。"; return 1; }
  [[ ! -L "$dir/.restore.lock" ]] || { echo "恢复锁文件是符号链接，拒绝操作。"; return 1; }
  exec {lock_fd}>"$dir/.restore.lock" || return 1
  flock -n "$lock_fd" || { echo "另一个恢复事务正在运行。"; return 1; }
  expected_root="$(basename "$root")"
  echo "可用备份："
  for archive in "$dir"/fail2ban-*.tar.gz; do
    [[ -f "$archive" && ! -L "$archive" ]] || continue
    printf '  %s\n' "$(basename "$archive")"
  done
  read -r -p "输入备份文件名: " choice
  [[ "$choice" =~ ^fail2ban-[0-9]{8}-[0-9]{6}\.tar\.gz$ ]] || {
    echo "备份文件名格式不正确。"
    return 1
  }
  archive="$dir/$choice"
  [[ -f "$archive" && ! -L "$archive" ]] || {
    echo "备份不存在或不是普通文件。"
    return 1
  }
  txn="$(mktemp -d "$dir/.restore.XXXXXX")" || return 1
  chmod 700 "$txn" || { rm -rf -- "$txn"; return 1; }
  stage="$txn/extracted"
  previous="$txn/previous"
  journal="$txn/journal"
  local_archive="$txn/archive.tar.gz"
  mkdir -m 700 "$stage" "$previous" || { rm -rf -- "$txn"; return 1; }
  : > "$journal" || { rm -rf -- "$txn"; return 1; }
  chmod 600 "$journal" || { rm -rf -- "$txn"; return 1; }
  if ! cp -- "$archive" "$local_archive" || ! chmod 600 "$local_archive"; then
    rm -rf -- "$txn"
    echo "无法安全暂存备份文件。"
    return 1
  fi
  if ! _anq_f2b_backup_validate_archive "$local_archive" "$expected_root"; then
    rm -rf -- "$txn"
    return 1
  fi
  if ! tar --no-same-owner --no-same-permissions -xzf "$local_archive" -C "$stage"; then
    rm -rf -- "$txn"
    echo "无法解压到隔离暂存目录。"
    return 1
  fi
  while IFS= read -r entry; do
    _anq_f2b_backup_is_override "$entry" "$expected_root" || continue
    rel="${entry#"$expected_root"/}"
    [[ "$rel" =~ ^(fail2ban\.local|jail\.local|fail2ban\.d/[A-Za-z0-9_.-]+\.conf|jail\.d/[A-Za-z0-9_.-]+\.conf)$ ]] || {
      echo "覆盖文件名包含不支持的字符，拒绝恢复：$entry"
      rm -rf -- "$txn"
      return 1
    }
    src="$stage/$expected_root/$rel"
    [[ -f "$src" && ! -L "$src" ]] || {
      echo "暂存文件不是普通文件，拒绝恢复：$entry"
      rm -rf -- "$txn"
      return 1
    }
    target="$root/$rel"
    parent="$(dirname "$target")"
    if [[ -e "$parent" || -L "$parent" ]]; then
      [[ -d "$parent" && ! -L "$parent" ]] || {
        echo "目标目录不是普通目录，拒绝恢复：$parent"
        rm -rf -- "$txn"
        return 1
      }
    fi
    if [[ -e "$target" || -L "$target" ]]; then
      [[ -f "$target" && ! -L "$target" ]] || {
        echo "目标文件不是普通文件，拒绝覆盖：$target"
        rm -rf -- "$txn"
        return 1
      }
    fi
    restore_files+=("$rel")
  done < <(tar -tzf "$local_archive")
  [[ "${#restore_files[@]}" -gt 0 ]] || {
    echo "备份中没有符合恢复范围的覆盖文件。"
    rm -rf -- "$txn"
    return 1
  }
  echo "恢复文件清单（不会删除备份中不存在的现有配置）："
  for rel in "${restore_files[@]}"; do
    target="$root/$rel"
    if [[ -e "$target" ]]; then
      printf '  [覆盖现有] %s\n' "$target"
    else
      printf '  [新建] %s\n' "$target"
    fi
  done
  echo "恢复前当前文件会暂存到：$txn/previous"
  echo "恢复后将执行 fail2ban-client -t；失败时自动回滚。"
  read -r -p "输入 RESTORE FAIL2BAN 确认恢复: " confirm
  [[ "$confirm" == "RESTORE FAIL2BAN" ]] || {
    echo "确认内容不匹配，未修改配置。"
    rm -rf -- "$txn"
    return 1
  }
  for rel in "${restore_files[@]}"; do
    target="$root/$rel"
    if [[ -f "$target" && ! -L "$target" ]]; then
      mkdir -p -- "$previous/$(dirname "$rel")" || {
        echo "无法准备当前配置备份目录，未修改配置。"
        rm -rf -- "$txn"
        return 1
      }
      cp -a -- "$target" "$previous/$rel" || {
        echo "当前配置备份失败，未修改任何配置。"
        rm -rf -- "$txn"
        return 1
      }
    fi
  done
  for rel in "${restore_files[@]}"; do
    parent="$root/$(dirname "$rel")"
    if [[ ! -d "$parent" ]]; then
      mkdir -m 0755 -- "$parent" || { failed=1; break; }
      created_dirs+=("$parent")
    fi
  done
  if [[ "$failed" -eq 0 ]]; then
    for rel in "${restore_files[@]}"; do
      src="$stage/$expected_root/$rel"
      target="$root/$rel"
      parent="$(dirname "$target")"
      tmp="$(mktemp "$parent/.anq-restore.XXXXXX")" || { failed=1; break; }
      if [[ -f "$target" && ! -L "$target" ]]; then
        mode="$(stat -c '%a' "$target")"
        uid="$(stat -c '%u' "$target")"
        gid="$(stat -c '%g' "$target")"
      else
        mode=640; uid=0; gid=0
      fi
      if [[ -f "$target" && ! -L "$target" ]]; then
        printf 'EXIST|%s\n' "$rel" >> "$journal" || { rm -f -- "$tmp"; failed=1; break; }
      else
        printf 'NEW|%s\n' "$rel" >> "$journal" || { rm -f -- "$tmp"; failed=1; break; }
      fi
      sync -f "$journal" 2>/dev/null || sync
      if ! install -o "$uid" -g "$gid" -m "$mode" -- "$src" "$tmp" ||
         ! mv -fT -- "$tmp" "$target"; then
        rm -f -- "$tmp"
        failed=1
        break
      fi
      applied+=("$rel")
    done
  fi
  if [[ "$failed" -eq 0 ]] && ! _anq_f2b_run 15 fail2ban-client -t; then
    echo "Fail2ban 配置语法检查失败，开始自动回滚。"
    failed=1
  fi
  if [[ "$failed" -ne 0 ]]; then
    for rel in "${applied[@]}"; do
      target="$root/$rel"
      if [[ -f "$previous/$rel" && ! -L "$previous/$rel" ]]; then
        tmp="$(mktemp "$(dirname "$target")/.anq-rollback.XXXXXX")" || {
          echo "严重：无法创建回滚临时文件：$target"
          rollback_failed=1
          continue
        }
        if cp -a -- "$previous/$rel" "$tmp" && mv -fT -- "$tmp" "$target"; then
          :
        else
          rm -f -- "$tmp"
          echo "严重：回滚失败：$target"
          rollback_failed=1
        fi
      else
        rm -f -- "$target" || { echo "严重：无法删除本次新建文件：$target"; rollback_failed=1; }
      fi
    done
    for ((count=${#created_dirs[@]}-1; count>=0; count--)); do
      rmdir -- "${created_dirs[$count]}" 2>/dev/null || true
    done
    if _anq_f2b_run 15 fail2ban-client -t; then
      echo "回滚后配置语法检查通过。"
    else
      echo "严重：回滚后配置语法检查仍失败，请立即人工检查。"
      rollback_failed=1
    fi
    if [[ "$rollback_failed" -eq 0 ]]; then
      rm -rf -- "$txn"
    else
      echo "回滚未能完整验证，保留当前配置快照与暂存文件：$txn"
    fi
    return 1
  fi
  rm -rf -- "$txn"
  echo "配置恢复成功，fail2ban-client -t 检查通过。"
  echo "Fail2ban 服务未重启；当前运行中的配置不会因此自动切换。"
)


_anq_fail2ban_backup_create() {
  local root="${ANQ_F2B_CONFIG_ROOT:-/etc/fail2ban}"
  local dir="${ANQ_F2B_BACKUP_DIR:-/var/backups/anq/fail2ban}"
  local stamp tmp final confirm base candidate dirpath rel
  local -a members=()
  echo "========== 创建 Fail2ban 配置备份 =========="
  if [[ ! -d "$root" || -L "$root" ]]; then
    echo "配置目录不存在或为符号链接，拒绝备份：$root"
    return 1
  fi
  if [[ -L "$dir" || ( -e "$dir" && ! -d "$dir" ) ]]; then
    echo "备份目录不是安全的普通目录，拒绝操作：$dir"
    return 1
  fi
  if ! mkdir -p -- "$dir" || ! chmod 700 -- "$dir"; then
    echo "无法创建或保护备份目录。"
    return 1
  fi
  base="$(basename "$root")"
  members=("$base")
  for dirpath in "$root/fail2ban.d" "$root/jail.d"; do
    if [[ -L "$dirpath" ]]; then
      echo "覆盖配置目录是符号链接，拒绝备份：$dirpath"
      return 1
    fi
    [[ -d "$dirpath" ]] && members+=("$base/${dirpath##*/}")
  done
  for candidate in "$root/fail2ban.local" "$root/jail.local" "$root"/fail2ban.d/*.conf "$root"/jail.d/*.conf; do
    [[ -e "$candidate" || -L "$candidate" ]] || continue
    if [[ -L "$candidate" || ! -f "$candidate" ]]; then
      echo "[跳过] 符号链接或非普通覆盖文件：$candidate"
      continue
    fi
    rel="${candidate#"$root"/}"
    members+=("$base/$rel")
  done
  stamp="$(date '+%Y%m%d-%H%M%S')"
  final="$dir/fail2ban-$stamp.tar.gz"
  if [[ -e "$final" || -L "$final" ]]; then
    echo "同名备份已存在，拒绝覆盖：$final"
    return 1
  fi
  echo "将只备份 local/drop-in 覆盖配置，不包含默认配置及其他目录。"
  echo "备份位置：$final"
  printf '备份条目：%s\n' "${members[@]}"
  echo "不会修改配置或重载服务。"
  read -r -p "输入 BACKUP FAIL2BAN 确认: " confirm
  [[ "$confirm" == "BACKUP FAIL2BAN" ]] || {
    echo "确认内容不匹配，未创建备份。"
    return 1
  }
  tmp="$(mktemp "$dir/.fail2ban-backup.XXXXXX")" || {
    echo "无法创建临时备份文件。"
    return 1
  }
  if ! tar --no-recursion -czf "$tmp" -C "$(dirname "$root")" -- "${members[@]}"; then
    rm -f -- "$tmp"
    echo "归档失败，已清理临时文件。"
    return 1
  fi
  if ! tar -tzf "$tmp" >/dev/null 2>&1 || ! chmod 600 -- "$tmp" || ! mv -- "$tmp" "$final"; then
    rm -f -- "$tmp"
    echo "备份验证、权限设置或原子发布失败，未保留不完整备份。"
    return 1
  fi
  echo "备份创建成功：$final"
  echo "恢复入口仅作用于备份中的 local/drop-in 覆盖文件；不会删除备份中不存在的现有配置，也不会重启服务。"
}

_anq_fail2ban_jail_settings() {
  local jail key output rc
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    echo "未安装 fail2ban-client。"
    return 0
  fi
  if ! _anq_f2b_run 8 fail2ban-client ping >/dev/null 2>&1; then
    echo "Fail2ban 服务端无响应，无法读取 jail 参数。"
    return 0
  fi
  read -r -p "输入已加载的 jail 名称（留空查看全部）: " jail
  if [[ -z "$jail" ]]; then
    local status
    status="$(_anq_f2b_run 8 fail2ban-client status 2>&1)" || {
      printf '%s\n' "$status"
      echo "读取 jail 列表失败。"
      return 0
    }
    jail="$(awk -F: '/Jail list:/ {sub(/^[[:space:]]*/, "", $2); print $2}' <<<"$status" | tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  elif ! _anq_f2b_jail_exists "$jail"; then
    echo "jail 不存在或未加载。"
    return 1
  fi
  [[ -n "$jail" ]] || { echo "没有可读取的 jail。"; return 0; }

  while IFS= read -r jail; do
    [[ -n "$jail" ]] || continue
    echo
    printf '========== %s 参数（只读） ==========\n' "$jail"
    for key in bantime findtime maxretry ignoreip; do
      if output="$(_anq_f2b_run 8 fail2ban-client get "$jail" "$key" 2>&1)"; then
        printf '%s：\n%s\n' "$key" "$output"
      else
        rc=$?
        printf '%s：当前版本/配置未提供或读取失败（退出码 %s）\n' "$key" "$rc"
        [[ -n "$output" ]] && printf '%s\n' "$output"
      fi
    done
  done <<<"$jail"
  echo
  echo "说明：仅读取 Fail2ban 运行时返回值；不推断配置文件优先级，也不修改配置。"
}

_anq_f2b_valid_ip() {
  local ip="$1"
  command -v python3 >/dev/null 2>&1 || {
    echo "缺少 python3，无法安全校验 IP；拒绝操作。" >&2
    return 1
  }
  python3 -c 'import ipaddress,sys; ipaddress.ip_address(sys.argv[1])' "$ip" >/dev/null 2>&1
}

_anq_f2b_jail_exists() {
  local wanted="$1" status
  [[ "$wanted" =~ ^[A-Za-z0-9_.-]+$ ]] || return 1
  status="$(_anq_f2b_run 8 fail2ban-client status 2>/dev/null)" || return 1
  awk -F: -v wanted="$wanted" '
    /Jail list:/ {
      sub(/^[[:space:]]*/, "", $2)
      n=split($2,a,",")
      for(i=1;i<=n;i++) {
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", a[i])
        if(a[i]==wanted) found=1
      }
    }
    END { exit(found ? 0 : 1) }
  ' <<<"$status"
}

_anq_f2b_ip_is_banned() {
  local jail="$1" ip="$2" status
  status="$(_anq_f2b_run 8 fail2ban-client status "$jail" 2>/dev/null)" || return 2
  awk -v wanted="$ip" '
    /Banned IP list:/ {
      seen=1
      sub(/^.*Banned IP list:[[:space:]]*/, "")
      n=split($0,a,/[[:space:]]+/)
      for(i=1;i<=n;i++) if(a[i]==wanted) found=1
    }
    END {
      if(found) exit 0
      if(seen) exit 1
      exit 2
    }
  ' <<<"$status"
}

_anq_fail2ban_change_ban() {
  local action="$1" jail ip confirmation current_remote status check_rc
  [[ "$action" == "banip" || "$action" == "unbanip" ]] || return 2
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    echo "未安装 fail2ban-client。"; return 1
  fi
  if ! _anq_f2b_run 8 fail2ban-client ping >/dev/null 2>&1; then
    echo "Fail2ban 服务端无响应，拒绝操作。"; return 1
  fi
  read -r -p "输入已加载的 jail 名称: " jail
  if ! _anq_f2b_jail_exists "$jail"; then
    echo "jail 不存在或未加载，拒绝操作。"; return 1
  fi
  read -r -p "输入目标 IP: " ip
  if ! _anq_f2b_valid_ip "$ip"; then
    echo "IP 地址格式无效，拒绝操作。"; return 1
  fi

  if [[ "$action" == "banip" ]]; then
    if _anq_f2b_ip_is_banned "$jail" "$ip"; then
      echo "该 IP 已在此 jail 中封禁，无需重复操作。"; return 1
    else
      check_rc=$?
      if [[ "$check_rc" -ne 1 ]]; then
        echo "无法可靠读取 jail 当前封禁列表，拒绝操作。"; return 1
      fi
    fi
    current_remote="${SSH_CONNECTION:-${SSH_CLIENT:-}}"
    current_remote="${current_remote%% *}"
    if [[ -n "$current_remote" && "$current_remote" == "$ip" ]]; then
      echo "拒绝封禁当前 SSH 会话来源 IP，以免锁定管理连接。"; return 1
    fi
    echo "警告：封禁会影响该 IP 访问此 jail 所保护的服务。"
    confirmation="BAN $jail $ip"
  else
    if ! _anq_f2b_ip_is_banned "$jail" "$ip"; then
      echo "该 IP 当前不在此 jail 的封禁列表中，拒绝解封。"; return 1
    fi
    echo "警告：解封会允许该 IP 再次访问此 jail 所保护的服务。"
    confirmation="UNBAN $jail $ip"
  fi
  printf '如确认，请完整输入：%s\n' "$confirmation"
  read -r -p "> " status
  if [[ "$status" != "$confirmation" ]]; then
    echo "确认内容不匹配，未执行操作。"; return 1
  fi
  if ! _anq_f2b_run 8 fail2ban-client set "$jail" "$action" "$ip"; then
    echo "Fail2ban 操作失败；请重新读取 jail 状态确认结果。"; return 1
  fi
  echo "操作命令已返回；正在复查 jail 状态："
  _anq_f2b_run 8 fail2ban-client status "$jail" || {
    echo "状态复查失败；请手动检查 Fail2ban。"; return 1
  }
  if [[ "$action" == "banip" ]]; then
    _anq_f2b_ip_is_banned "$jail" "$ip" || {
      echo "复查未确认该 IP 已封禁；请人工检查 Fail2ban 状态。"; return 1
    }
  else
    if _anq_f2b_ip_is_banned "$jail" "$ip"; then
      echo "复查发现该 IP 仍处于封禁状态；请人工检查 Fail2ban。"; return 1
    else
      local verify_rc=$?
      [[ "$verify_rc" -eq 1 ]] || {
        echo "无法确认解封结果；请人工检查 Fail2ban。"; return 1
      }
    fi
  fi
  echo "状态复查确认操作结果。"
}
