#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd)"
source "$ROOT_DIR/lib/fail2ban_audit.sh"
_anq_f2b_require_root() { return 0; } # Isolated test fixture; production still requires root.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
export PATH="$work/bin:$PATH"
export F2B_CALL_LOG="$work/calls.log"
export F2B_BANNED_FILE="$work/banned.txt"
printf '%s\n' "192.0.2.10" "198.51.100.20" > "$F2B_BANNED_FILE"

cat > "$work/bin/systemctl" <<'SH'
#!/usr/bin/env bash
case "$1" in
  is-active) [[ "${F2B_SERVICE_INACTIVE:-0}" == "1" ]] && exit 3; exit 0 ;;
  is-enabled) echo enabled; exit 0 ;;
  *) exit 0 ;;
esac
SH
cat > "$work/bin/journalctl" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "WARNING test warning line" "ERROR test error line" "normal service line"
SH
chmod +x "$work/bin/journalctl"

cat > "$work/bin/fail2ban-client" <<'SH'
#!/usr/bin/env bash
case "$1" in
  version) echo "1.1.0-test" ;;
  ping) [[ "${F2B_PING_FAIL:-0}" == "1" ]] && exit 1; echo "Server replied: pong" ;;
  status)
    if [[ "$#" -eq 1 ]]; then
      cat <<'OUT'
Status
|- Number of jail:  2
\`- Jail list: sshd, nginx-http-auth
OUT
    elif [[ "$2" == "sshd" ]]; then
      [[ "${F2B_FAIL_JAIL_STATUS:-0}" == "1" ]] && exit 1
      printf 'Status for the jail: sshd\n'
      printf '|- Filter\n|  |- Currently failed: 1\n|  \`- Total failed: 12\n\`- Actions\n'
      printf '   |- Currently banned: '
      wc -l < "$F2B_BANNED_FILE" | tr -d ' '
      if [[ "${F2B_NO_BANNED_LABEL:-0}" != "1" ]]; then
        printf '\n   \`- Banned IP list: '
        tr '\n' ' ' < "$F2B_BANNED_FILE"
        printf '\n'
      fi
    elif [[ "$2" == "nginx-http-auth" ]]; then
      echo "Status for the jail: nginx-http-auth"
    else
      exit 2
    fi
    ;;
  get)
    jail="$2"; key="$3"
    [[ "$jail" == "sshd" || "$jail" == "nginx-http-auth" ]] || exit 2
    case "$key" in
      bantime) echo "3600" ;;
      findtime) echo "600" ;;
      maxretry) echo "5" ;;
      ignoreip) echo "127.0.0.1/8 ::1" ;;
      *) exit 2 ;;
    esac
    ;;
  set)
    printf '%s\n' "$*" >> "$F2B_CALL_LOG"
    jail="$2"; action="$3"; ip="$4"
    [[ "$jail" == "sshd" ]] || exit 2
    if [[ "$action" == "banip" ]]; then
      grep -Fxq "$ip" "$F2B_BANNED_FILE" || echo "$ip" >> "$F2B_BANNED_FILE"
    elif [[ "$action" == "unbanip" ]]; then
      grep -Fxv "$ip" "$F2B_BANNED_FILE" > "$F2B_BANNED_FILE.tmp" || true
      mv "$F2B_BANNED_FILE.tmp" "$F2B_BANNED_FILE"
    else exit 2; fi
    echo "1"
    ;;
  reload)
    printf '%s\n' "reload" >> "$F2B_CALL_LOG"
    [[ "${F2B_RELOAD_FAIL:-0}" == "1" ]] && exit 1
    echo "OK: configuration reloaded"
    ;;
  -t) [[ "${F2B_TEST_CONFIG_FAIL_ALWAYS:-0}" == "1" ]] && exit 1; if [[ "${F2B_TEST_CONFIG_FAIL_ONCE:-0}" == "1" && ! -e "${F2B_CONFIG_FAIL_MARKER:-/nonexistent}" ]]; then : > "${F2B_CONFIG_FAIL_MARKER}"; exit 1; fi; echo "OK: configuration test is successful" ;;
  *) exit 2 ;;
esac
SH
chmod +x "$work/bin/"*

out="$(_anq_fail2ban_overview)"
grep -Fq '服务状态：运行中' <<<"$out" || { echo "FAIL: service state missing" >&2; exit 1; }
grep -Fq 'Server replied: pong' <<<"$out" || { echo "FAIL: client ping missing" >&2; exit 1; }

out="$(_anq_fail2ban_jails)"
grep -Fq 'Jail list: sshd, nginx-http-auth' <<<"$out" || { echo "FAIL: jail list missing" >&2; exit 1; }
grep -Fq 'Currently banned: 2' <<<"$out" || { echo "FAIL: jail ban stats missing" >&2; exit 1; }
grep -Fq '192.0.2.10' <<<"$out" || { echo "FAIL: banned IP list missing" >&2; exit 1; }
grep -Fq 'nginx-http-auth jail 详情' <<<"$out" || { echo "FAIL: second jail detail missing" >&2; exit 1; }

out="$(_anq_fail2ban_config_audit)"
grep -Fq 'configuration test is successful' <<<"$out" || { echo "FAIL: config test output missing" >&2; exit 1; }

unset SSH_CONNECTION
out="$(_anq_fail2ban_change_ban banip <<< $'sshd\n203.0.113.8\nBAN sshd 203.0.113.8')"
grep -Fq '状态复查确认操作结果' <<<"$out" || { echo "FAIL: manual ban was not verified" >&2; exit 1; }
grep -Fq 'set sshd banip 203.0.113.8' "$F2B_CALL_LOG" || { echo "FAIL: ban command not called with validated arguments" >&2; exit 1; }

out="$(_anq_fail2ban_change_ban unbanip <<< $'sshd\n192.0.2.10\nUNBAN sshd 192.0.2.10')"
grep -Fq '状态复查确认操作结果' <<<"$out" || { echo "FAIL: manual unban was not verified" >&2; exit 1; }
grep -Fq 'set sshd unbanip 192.0.2.10' "$F2B_CALL_LOG" || { echo "FAIL: unban command not called with validated arguments" >&2; exit 1; }

if _anq_fail2ban_change_ban banip <<< $'sshd\n203.0.113.9\nwrong'; then
  echo "FAIL: mismatched confirmation unexpectedly succeeded" >&2; exit 1
fi
if SSH_CONNECTION='203.0.113.8 45678 192.0.2.1 22' _anq_fail2ban_change_ban banip <<< $'sshd\n203.0.113.8\nBAN sshd 203.0.113.8'; then
  echo "FAIL: current SSH peer was not protected from manual ban" >&2; exit 1
fi

echo "PASS: read-only Fail2ban service, jail, ban statistics and config-test inspection"
echo "PASS: guarded manual ban/unban require exact confirmation, validate jail/IP, protect current SSH peer and verify results"

before="$(wc -l < "$F2B_CALL_LOG")"
if F2B_FAIL_JAIL_STATUS=1 _anq_fail2ban_change_ban banip <<< $'sshd\n203.0.113.10\nBAN sshd 203.0.113.10'; then
  echo "FAIL: unreadable jail status unexpectedly allowed a ban" >&2; exit 1
fi
after="$(wc -l < "$F2B_CALL_LOG")"
[[ "$before" -eq "$after" ]] || { echo "FAIL: ban command ran despite unreadable jail status" >&2; exit 1; }
echo "PASS: unreadable jail state fails closed without issuing a ban"

# The parser must distinguish an empty list from an unreadable/malformed status.
printf '%s\n' '2001:db8::10' > "$F2B_BANNED_FILE"
_anq_f2b_ip_is_banned sshd '2001:db8::10' || { echo "FAIL: IPv6 banned IP was not detected" >&2; exit 1; }
: > "$F2B_BANNED_FILE"
if _anq_f2b_ip_is_banned sshd '2001:db8::10'; then
  echo "FAIL: empty banned list reported an IP as banned" >&2; exit 1
else
  [[ "$?" -eq 1 ]] || { echo "FAIL: empty banned list was not treated as readable" >&2; exit 1; }
fi
if F2B_NO_BANNED_LABEL=1 _anq_f2b_ip_is_banned sshd '2001:db8::10'; then
  echo "FAIL: missing Banned IP list label was accepted" >&2; exit 1
else
  [[ "$?" -eq 2 ]] || { echo "FAIL: missing Banned IP list label did not fail closed" >&2; exit 1; }
fi
echo "PASS: banned IP parser handles IPv4/IPv6, empty lists and malformed status safely"

# Read-only runtime jail settings: supported values are displayed; no set command is issued.
before="$(wc -l < "$F2B_CALL_LOG")"
out="$(_anq_fail2ban_jail_settings <<< 'sshd')"
for expected in 'bantime：' '3600' 'findtime：' '600' 'maxretry：' '5' 'ignoreip：' '127.0.0.1/8 ::1'; do
  grep -Fq "$expected" <<<"$out" || { echo "FAIL: jail setting missing: $expected" >&2; exit 1; }
done
after="$(wc -l < "$F2B_CALL_LOG")"
[[ "$before" -eq "$after" ]] || { echo "FAIL: read-only settings inspection invoked a ban mutation" >&2; exit 1; }
echo "PASS: read-only jail bantime/findtime/maxretry/ignoreip inspection"

# Read-only local/drop-in configuration preview, isolated under the test temp root.
cfg="$work/fail2ban-config"
mkdir -p "$cfg/fail2ban.d" "$cfg/jail.d"
printf '[DEFAULT]\nbantime = 1h\n' > "$cfg/jail.local"
printf '[sshd]\nenabled = true\n' > "$cfg/jail.d/sshd.conf"
printf '[sshd]\nmaxretry = 4\n' > "$cfg/jail.d/sshd.conf"
ln -s "$cfg/jail.local" "$cfg/jail.d/linked.conf"
out="$(ANQ_F2B_CONFIG_ROOT="$cfg" _anq_fail2ban_config_preview)"
grep -Fq 'bantime = 1h' <<<"$out" || { echo "FAIL: jail.local content not previewed" >&2; exit 1; }
grep -Fq 'maxretry = 4' <<<"$out" || { echo "FAIL: jail.d content not previewed" >&2; exit 1; }
grep -Fq '[跳过] 符号链接或非普通文件。' <<<"$out" || { echo "FAIL: symlink config was not skipped" >&2; exit 1; }
grep -Fq '不会修改文件、重载服务或推断配置优先级' <<<"$out" || { echo "FAIL: preview safety notice missing" >&2; exit 1; }
echo "PASS: read-only Fail2ban config preview shows overrides and skips symlinks"

# Preview bounds: oversized files and content beyond the line cap are not printed.
head -c 262145 /dev/zero > "$cfg/jail.d/oversized.conf"
seq 1 301 | sed 's/^/LINE_/' > "$cfg/jail.d/long.conf"
out="$(ANQ_F2B_CONFIG_ROOT="$cfg" _anq_fail2ban_config_preview)"
grep -Fq '超过 256 KiB 预览上限' <<<"$out" || { echo "FAIL: oversized config was not skipped" >&2; exit 1; }
grep -Fq '文件超过 300 行，仅显示前 300 行' <<<"$out" || { echo "FAIL: long config truncation notice missing" >&2; exit 1; }
[[ "$out" != *'LINE_301'* ]] || { echo "FAIL: preview exceeded 300-line cap" >&2; exit 1; }
echo "PASS: config preview enforces file-size and line-count limits"

# Confirmed config backup is isolated, private, validated, and non-destructive.
backup_dir="$work/fail2ban-backups"
if ANQ_F2B_CONFIG_ROOT="$cfg" ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_backup_create <<< 'wrong'; then
  echo "FAIL: backup accepted an incorrect confirmation" >&2; exit 1
fi
[[ ! -e "$backup_dir"/fail2ban-*.tar.gz ]] || { echo "FAIL: incorrect confirmation created an archive" >&2; exit 1; }
out="$(ANQ_F2B_CONFIG_ROOT="$cfg" ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_backup_create <<< 'BACKUP FAIL2BAN')"
grep -Fq '备份创建成功：' <<<"$out" || { echo "FAIL: confirmed backup was not created" >&2; exit 1; }
archive=( "$backup_dir"/fail2ban-*.tar.gz )
[[ "${#archive[@]}" -eq 1 && -f "${archive[0]}" && ! -L "${archive[0]}" ]] || { echo "FAIL: expected one regular backup archive" >&2; exit 1; }
[[ "$(stat -c '%a' "${archive[0]}")" == "600" ]] || { echo "FAIL: backup archive permissions are not 600" >&2; exit 1; }
archive_listing="$(tar -tzf "${archive[0]}")"
grep -Fq 'fail2ban-config/jail.local' <<<"$archive_listing" || { echo "FAIL: backup archive missing config content" >&2; exit 1; }
out="$(ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_backup_list)"
grep -Fq 'fail2ban-' <<<"$out" || { echo "FAIL: backup listing omitted archive" >&2; exit 1; }
grep -Fq '归档完整性：通过' <<<"$out" || { echo "FAIL: valid archive integrity was not reported" >&2; exit 1; }
grep -Eq 'SHA-256：[0-9a-f]{64}' <<<"$out" || { echo "FAIL: archive SHA-256 was not displayed" >&2; exit 1; }
printf 'not a tar archive' > "$backup_dir/fail2ban-corrupt.tar.gz"
out="$(ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_backup_list)"
grep -Fq '归档完整性：失败' <<<"$out" || { echo "FAIL: corrupt archive was not detected" >&2; exit 1; }
echo "PASS: Fail2ban backup requires exact confirmation, validates archive, protects permissions, lists backups and detects corruption"

# Archive preview must only accept entries under the expected root.
valid_name="$(basename "${archive[0]}")"
if ! out="$(ANQ_F2B_CONFIG_ROOT="$cfg" ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_backup_preview <<< "$valid_name")"; then echo "FAIL: backup preview command failed: $out" >&2; exit 1; fi
grep -Fq '归档路径与成员类型检查：通过' <<<"$out" || { echo "FAIL: valid backup preview was rejected" >&2; exit 1; }
grep -Fq '只读预览，不解压' <<<"$out" || { echo "FAIL: preview did not state non-extraction boundary" >&2; exit 1; }
printf 'payload\n' > "$work/payload"
bad_archive="$backup_dir/fail2ban-20990101-010101.tar.gz"
tar -czf "$bad_archive" --transform='s|^payload$|fail2ban-config/../../escape|' -C "$work" payload
if _anq_f2b_backup_validate_archive "$bad_archive" "fail2ban-config" >/dev/null 2>&1; then
  echo "FAIL: path traversal archive was accepted" >&2; exit 1
fi
echo "PASS: backup preview validates archive root and rejects path traversal entries"
grep -Fq 'fail2ban-config/jail.local' <<<"$out" || { echo "FAIL: preview omitted the selected override file" >&2; exit 1; }
grep -Fq '默认配置和其他目录不覆盖' <<<"$out" || { echo "FAIL: preview did not state restore scope" >&2; exit 1; }
ln -s payload "$work/archive-link"
symlink_archive="$backup_dir/fail2ban-20990101-010102.tar.gz"
tar -czf "$symlink_archive" --transform='s|^archive-link$|fail2ban-config/jail.local|' -C "$work" archive-link
if _anq_f2b_backup_validate_archive "$symlink_archive" "fail2ban-config" >/dev/null 2>&1; then
  echo "FAIL: archive containing a symlink was accepted" >&2; exit 1
fi
ln "$work/payload" "$work/archive-hardlink"
hardlink_archive="$backup_dir/fail2ban-20990101-010103.tar.gz"
tar -czf "$hardlink_archive" --transform='s|^payload$|fail2ban-config/payload|' --transform='s|^archive-hardlink$|fail2ban-config/jail.local|' -C "$work" payload archive-hardlink
if _anq_f2b_backup_validate_archive "$hardlink_archive" "fail2ban-config" >/dev/null 2>&1; then
  echo "FAIL: archive containing a hardlink was accepted" >&2; exit 1
fi
echo "PASS: backup preview scopes restore to override files and rejects symlink/hardlink members"

# Restore replaces only archived overrides and rolls back if the config test fails.
printf '%s\n' '[DEFAULT]' 'bantime = 99h' > "$cfg/jail.local"
printf '%s\n' '[sshd]' 'enabled = false' > "$cfg/jail.d/sshd.conf"
valid_name="$(basename "${archive[0]}")"
out="$(ANQ_F2B_CONFIG_ROOT="$cfg" ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_backup_restore <<< "$(printf '%s\n%s\n' "$valid_name" 'RESTORE FAIL2BAN')")"
grep -Fq '配置恢复成功' <<<"$out" || { echo "FAIL: valid restore did not complete: $out" >&2; exit 1; }
flock -n "$backup_dir/.restore.lock" -c true || { echo "FAIL: restore lock remained held after function return" >&2; exit 1; }
grep -Fq 'bantime = 1h' "$cfg/jail.local" || { echo "FAIL: restore did not restore existing file" >&2; exit 1; }
grep -Fq 'maxretry = 4' "$cfg/jail.d/sshd.conf" || { echo "FAIL: restore did not restore drop-in file" >&2; exit 1; }

printf '%s\n' '[DEFAULT]' 'bantime = 77h' > "$cfg/jail.local"
export F2B_TEST_CONFIG_FAIL_ONCE=1
export F2B_CONFIG_FAIL_MARKER="$work/config-fail-once"
if ANQ_F2B_CONFIG_ROOT="$cfg" ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_backup_restore <<< "$(printf '%s\n%s\n' "$valid_name" 'RESTORE FAIL2BAN')"; then
  echo "FAIL: syntax failure restore unexpectedly succeeded" >&2; exit 1
fi
grep -Fq 'bantime = 77h' "$cfg/jail.local" || { echo "FAIL: failed restore did not roll back prior config" >&2; exit 1; }
unset F2B_TEST_CONFIG_FAIL_ONCE F2B_CONFIG_FAIL_MARKER

# If rollback cannot be validated, preserve the snapshot for manual recovery.
printf '%s\n' '[DEFAULT]' 'bantime = 88h' > "$cfg/jail.local"
export F2B_TEST_CONFIG_FAIL_ALWAYS=1
if ANQ_F2B_CONFIG_ROOT="$cfg" ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_backup_restore <<< "$(printf '%s\n%s\n' "$valid_name" 'RESTORE FAIL2BAN')"; then
  echo "FAIL: persistent config-test failure unexpectedly succeeded" >&2; exit 1
fi
grep -Fq 'bantime = 88h' "$cfg/jail.local" || { echo "FAIL: rollback did not preserve the current file" >&2; exit 1; }
shopt -s nullglob
preserved_txns=( "$backup_dir"/.restore.* )
shopt -u nullglob
[[ "${#preserved_txns[@]}" -gt 0 ]] || { echo "FAIL: recovery snapshot was deleted after failed rollback validation" >&2; exit 1; }
unset F2B_TEST_CONFIG_FAIL_ALWAYS
echo "PASS: Fail2ban restore atomically replaces overrides, rolls back syntax failures and preserves snapshots if rollback validation fails"

# Simulate a process interruption after two journaled file operations.
interrupted="$backup_dir/.restore.interrupted01"
mkdir -m 700 -p "$interrupted/previous"
printf '%s\n' '[DEFAULT]' 'bantime = 1h' > "$interrupted/previous/jail.local"
printf '%s\n' '[DEFAULT]' 'bantime = 55h' > "$cfg/jail.local"
printf '%s\n' '[sshd]' 'enabled = true' > "$cfg/jail.d/recovery-new.conf"
printf '%s\n' 'EXIST|jail.local' 'NEW|jail.d/recovery-new.conf' > "$interrupted/journal"
_anq_f2b_restore_recover_txn "$cfg" "$interrupted" >/dev/null
grep -Fq 'bantime = 1h' "$cfg/jail.local" || { echo "FAIL: interrupted recovery did not restore original file" >&2; exit 1; }
[[ ! -e "$cfg/jail.d/recovery-new.conf" ]] || { echo "FAIL: interrupted recovery did not remove newly created file" >&2; exit 1; }
[[ ! -e "$interrupted" ]] || { echo "FAIL: successful interrupted recovery did not clean transaction" >&2; exit 1; }
echo "PASS: journal recovery restores original files and removes transaction-created files"

# Guarded reload: syntax failures and missing confirmation must never issue reload.
mkdir -p "$backup_dir"
: > "$F2B_CALL_LOG"
if F2B_TEST_CONFIG_FAIL_ALWAYS=1 ANQ_F2B_CONFIG_ROOT="$cfg" ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_reload <<< "RELOAD FAIL2BAN"; then
  echo "FAIL: reload proceeded despite invalid configuration" >&2; exit 1
fi
! grep -Fxq reload "$F2B_CALL_LOG" || { echo "FAIL: syntax failure still issued reload" >&2; exit 1; }
if ANQ_F2B_CONFIG_ROOT="$cfg" ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_reload <<< "no"; then
  echo "FAIL: reload proceeded without exact confirmation" >&2; exit 1
fi
! grep -Fxq reload "$F2B_CALL_LOG" || { echo "FAIL: missing confirmation still issued reload" >&2; exit 1; }

: > "$F2B_CALL_LOG"
out="$(ANQ_F2B_CONFIG_ROOT="$cfg" ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_reload <<< "RELOAD FAIL2BAN")"
grep -Fq 'reload 命令完成' <<<"$out" || { echo "FAIL: confirmed reload did not complete: $out" >&2; exit 1; }
grep -Fxq reload "$F2B_CALL_LOG" || { echo "FAIL: confirmed reload command was not issued" >&2; exit 1; }
flock -n "$backup_dir/.restore.lock" -c true || { echo "FAIL: reload lock remained held after function return" >&2; exit 1; }

: > "$F2B_CALL_LOG"
if F2B_RELOAD_FAIL=1 ANQ_F2B_CONFIG_ROOT="$cfg" ANQ_F2B_BACKUP_DIR="$backup_dir" _anq_fail2ban_reload <<< "RELOAD FAIL2BAN"; then
  echo "FAIL: simulated reload command failure was reported as success" >&2; exit 1
fi
grep -Fxq reload "$F2B_CALL_LOG" || { echo "FAIL: simulated reload command failure did not reach mock" >&2; exit 1; }
echo "PASS: guarded Fail2ban reload requires healthy service, valid config and exact confirmation; reload failures are reported without auto-restart"



# Empty selection must split the comma-separated jail list into separate records.
out="$(_anq_fail2ban_jail_settings <<< '')"
grep -Fq '========== sshd 参数（只读） ==========' <<<"$out" || { echo "FAIL: blank selection omitted first jail" >&2; exit 1; }
grep -Fq '========== nginx-http-auth 参数（只读） ==========' <<<"$out" || { echo "FAIL: blank selection did not split jail list" >&2; exit 1; }
[[ "$(grep -c '^bantime：$' <<<"$out")" -eq 2 ]] || { echo "FAIL: blank selection did not query each jail independently" >&2; exit 1; }
[[ "$out" != *'\\n'* ]] || { echo "FAIL: jail settings output contains literal \\n sequences" >&2; exit 1; }
echo "PASS: blank selection enumerates each jail and prints real line breaks"


# Read-only runtime diagnostics should enumerate loaded jails and expose their counters.
out="$(_anq_fail2ban_diagnostics)"
grep -Fq '当前加载 jail 数量：2' <<<"$out" || { echo "FAIL: diagnostics did not count loaded jails: $out" >&2; exit 1; }
grep -Fq 'Currently failed: 1' <<<"$out" || { echo "FAIL: diagnostics omitted jail counters: $out" >&2; exit 1; }
grep -Fq '本功能只读' <<<"$out" || { echo "FAIL: diagnostics omitted read-only boundary" >&2; exit 1; }
echo "PASS: read-only Fail2ban diagnostics report service, loaded jails and jail counters"


# Fault cases: inactive service, unreachable daemon and an unreadable jail must be visible.
out="$(F2B_SERVICE_INACTIVE=1 F2B_PING_FAIL=1 F2B_FAIL_JAIL_STATUS=1 _anq_fail2ban_diagnostics)"
grep -Fq '服务状态：inactive' <<<"$out" || { echo "FAIL: diagnostics missed inactive service: $out" >&2; exit 1; }
grep -Fq '客户端连接：failed' <<<"$out" || { echo "FAIL: diagnostics missed failed ping: $out" >&2; exit 1; }
grep -Fq '异常：无法读取该 jail 状态。' <<<"$out" || { echo "FAIL: diagnostics missed unreadable jail: $out" >&2; exit 1; }
grep -Fq '发现需要人工核查' <<<"$out" || { echo "FAIL: diagnostics did not flag fault state: $out" >&2; exit 1; }
grep -Fq 'WARNING test warning line' <<<"$out" || { echo "FAIL: diagnostics omitted warning logs: $out" >&2; exit 1; }
grep -Fq 'ERROR test error line' <<<"$out" || { echo "FAIL: diagnostics omitted error logs: $out" >&2; exit 1; }
echo "PASS: Fail2ban diagnostics surface inactive service, failed ping, unreadable jail and warning/error logs"
