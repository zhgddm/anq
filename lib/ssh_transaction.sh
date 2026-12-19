#!/usr/bin/env bash
# ANQ policy transaction coordinator and rollback/confirmation state machine.
# Helpers are safe to test with temporary paths and callback doubles.

_anq_policy_transaction() {
  local backup_cb="${1:-}" schedule_cb="${2:-}" prepare_cb="${3:-}"
  local install_cb="${4:-}" validate_cb="${5:-}" reload_cb="${6:-}"
  local rollback_cb="${7:-}" cancel_cb="${8:-}" confirm_cb="${9:-}"
  local cb
  for cb in "$backup_cb" "$schedule_cb" "$prepare_cb" "$install_cb" "$validate_cb" "$reload_cb" "$rollback_cb" "$cancel_cb" "$confirm_cb"; do
    [[ -n "$cb" ]] && declare -F "$cb" >/dev/null || {
      echo "[事务] 回调缺失或不可调用，拒绝执行。" >&2
      return 9
    }
  done

  "$backup_cb" || { echo "[事务] 备份失败，未安排变更。" >&2; return 10; }
  "$schedule_cb" || { echo "[事务] 自动回滚计时器启动失败，未变更配置。" >&2; return 11; }

  if ! "$prepare_cb"; then
    echo "[事务] 候选配置准备失败，取消回滚计时器。" >&2
    "$cancel_cb" || echo "[警告] 计时器未能取消，请检查其状态。" >&2
    return 12
  fi
  if ! "$install_cb"; then
    echo "[事务] 配置安装失败，尝试立即回滚（安装可能已部分完成）。" >&2
    if "$rollback_cb"; then
      "$cancel_cb" || echo "[严重] 已回滚，但计时器取消失败；回滚服务仍须保留状态检查。" >&2
    else
      echo "[严重] 安装失败且立即回滚失败；必须保留自动回滚机制。" >&2
    fi
    return 13
  fi

  if ! "$validate_cb" || ! "$reload_cb"; then
    echo "[事务] 配置验证或 SSH 重载失败，开始立即回滚。" >&2
    if "$rollback_cb"; then
      "$cancel_cb" || echo "[严重] 已回滚，但计时器取消失败；请检查待执行任务。" >&2
    else
      echo "[严重] 立即回滚失败；必须保留自动回滚机制。" >&2
    fi
    return 14
  fi

  if ! "$confirm_cb"; then
    echo "[事务] 未完成安全确认；自动回滚保持启用。" >&2
    return 15
  fi
  echo "[事务] 用户确认成功，策略事务完成。"
  return 0
}

# State transitions are serialized by one persistent flock file:
# pending -> rolling_back -> rolled_back
# pending -> confirmed
# rollback_failed may be retried by another rollback service invocation.
_anq_state_write() {
  local state_file="$1" value="$2" tmp
  [[ -n "$state_file" && -n "$value" ]] || return 2
  [[ -f "$state_file" && ! -L "$state_file" ]] || return 1
  tmp="$(mktemp "$(dirname -- "$state_file")/.anq-state.XXXXXX")" || return 1
  ( umask 077; printf '%s\n' "$value" > "$tmp" ) || { rm -f -- "$tmp"; return 1; }
  chmod 0600 "$tmp" || { rm -f -- "$tmp"; return 1; }
  mv -f -- "$tmp" "$state_file"
}

_anq_rollback_guarded() (
  local lock_file="$1" state_file="$2" rollback_callback="$3" state
  [[ -n "$lock_file" && -n "$state_file" && -n "$rollback_callback" ]] || return 2
  declare -F "$rollback_callback" >/dev/null || return 2
  command -v flock >/dev/null 2>&1 || return 1
  umask 077
  [[ -f "$state_file" && ! -L "$state_file" && ! -L "$lock_file" ]] || { echo "[事务] 状态/锁文件缺失或为符号链接，拒绝操作。" >&2; return 1; }
  exec 9>"$lock_file" || return 1
  flock -x 9 || return 1
  state="$(cat -- "$state_file")"
  case "$state" in
    confirmed|rolled_back|aborted) return 0 ;;
    pending|rollback_failed) ;;
    rolling_back)
      echo "[回滚] 事务已处于 rolling_back；需要人工检查后再恢复。" >&2
      return 1
      ;;
    *) echo "[回滚] 未知事务状态：$state；拒绝操作。" >&2; return 1 ;;
  esac
  _anq_state_write "$state_file" rolling_back || return 1
  if "$rollback_callback"; then
    _anq_state_write "$state_file" rolled_back
    return $?
  fi
  _anq_state_write "$state_file" rollback_failed || true
  return 1
)

_anq_confirm_guarded() (
  local lock_file="$1" state_file="$2" unit="$3" state
  [[ -n "$lock_file" && -n "$state_file" && -n "$unit" ]] || return 2
  command -v flock >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 || return 1
  umask 077
  [[ -f "$state_file" && ! -L "$state_file" && ! -L "$lock_file" ]] || { echo "[事务] 状态/锁文件缺失或为符号链接，拒绝操作。" >&2; return 1; }
  exec 9>"$lock_file" || return 1
  flock -x 9 || return 1
  state="$(cat -- "$state_file")"
  if [[ "$state" != pending ]]; then
    echo "[确认失败] 事务状态为 $state，不能确认保留策略。" >&2
    return 1
  fi
  # Persist confirmation while holding the same lock. Any already-queued
  # rollback service will acquire the lock afterwards and become a no-op.
  _anq_state_write "$state_file" confirmed || return 1
  if ! systemctl stop "$unit.timer"; then
    echo "[警告] 已写入 confirmed 状态；timer 停止失败，但回滚服务将因状态检查而退出。" >&2
  fi
  return 0
)

_anq_cancel_guarded() (
  local lock_file="$1" state_file="$2" unit="$3" state
  [[ -n "$lock_file" && -n "$state_file" && -n "$unit" ]] || return 2
  command -v flock >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 || return 1
  umask 077
  [[ -f "$state_file" && ! -L "$state_file" && ! -L "$lock_file" ]] || { echo "[事务] 状态/锁文件缺失或为符号链接，拒绝操作。" >&2; return 1; }
  exec 9>"$lock_file" || return 1
  flock -x 9 || return 1
  state="$(cat -- "$state_file")"
  case "$state" in
    pending) _anq_state_write "$state_file" aborted || return 1 ;;
    aborted|rolled_back) ;;
    *)
      echo "[取消失败] 事务状态为 $state；拒绝停止自动回滚。" >&2
      return 1
      ;;
  esac
  if ! systemctl stop "$unit.timer"; then
    echo "[警告] 状态已安全终结为 $state；timer 停止失败，但回滚服务将因状态检查而退出。" >&2
  fi
  return 0
)
