#!/usr/bin/env bash
# ANQ policy transaction coordinator.
# Callbacks are function names supplied by the caller; this module performs no
# host operations itself and is safe to exercise with test doubles.

_anq_policy_transaction() {
  local backup_cb="$1" schedule_cb="$2" prepare_cb="$3"
  local install_cb="$4" validate_cb="$5" reload_cb="$6"
  local rollback_cb="$7" cancel_cb="$8" confirm_cb="$9"
  local scheduled=0 installed=0

  "$backup_cb" || { echo "[事务] 备份失败，未安排变更。" >&2; return 10; }
  "$schedule_cb" || { echo "[事务] 自动回滚计时器启动失败，未变更配置。" >&2; return 11; }
  scheduled=1

  if ! "$prepare_cb"; then
    echo "[事务] 候选配置准备失败，取消回滚计时器。" >&2
    "$cancel_cb" || echo "[警告] 计时器未能取消，请检查其状态。" >&2
    return 12
  fi
  if ! "$install_cb"; then
    echo "[事务] 配置安装失败，取消回滚计时器。" >&2
    "$cancel_cb" || echo "[警告] 计时器未能取消，请检查其状态。" >&2
    return 13
  fi
  installed=1

  if ! "$validate_cb" || ! "$reload_cb"; then
    echo "[事务] 配置验证或 SSH 重载失败，开始立即回滚。" >&2
    if "$rollback_cb"; then
      if ! "$cancel_cb"; then
        echo "[严重] 已回滚，但计时器取消失败；请勿删除备份或忽略待执行任务。" >&2
      fi
    else
      echo "[严重] 立即回滚失败；必须保留自动回滚计时器。" >&2
    fi
    return 14
  fi

  # Confirmation callback must atomically serialize confirmation against the
  # timer's rollback action (e.g. using one shared flock lock). It returns 0
  # only after the timer can no longer begin a rollback.
  if ! "$confirm_cb"; then
    echo "[事务] 未完成安全确认；自动回滚保持启用。" >&2
    return 15
  fi

  echo "[事务] 用户确认成功，策略事务完成。"
  return 0
}

#!/usr/bin/env bash
# Lock primitives for serializing a timer rollback against user confirmation.
# The rollback callback MUST use _anq_rollback_guarded.

_anq_rollback_guarded() {
  local lock_file="$1" rolled_back_marker="$2" rollback_callback="$3"
  [[ -n "$lock_file" && -n "$rolled_back_marker" ]] || return 2
  exec 9>"$lock_file" || return 1
  # Confirmation owns the lock: the timer must not modify SSH configuration.
  if ! flock -n 9; then
    exec 9>&-
    return 0
  fi
  if "$rollback_callback"; then
    : > "$rolled_back_marker"
    return 0
  fi
  return 1
}

_anq_confirm_guarded() {
  local lock_file="$1" rolled_back_marker="$2" unit="$3"
  [[ -n "$lock_file" && -n "$rolled_back_marker" && -n "$unit" ]] || return 2
  command -v flock >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 || return 1
  exec 9>"$lock_file" || return 1
  flock -x 9 || { exec 9>&-; return 1; }
  if [[ -e "$rolled_back_marker" ]]; then
    echo "[确认失败] 自动回滚已经执行；不能确认保留策略。" >&2
    return 1
  fi
  systemctl stop "$unit.timer" || return 1
  systemctl stop "$unit.service" 2>/dev/null || true
  if systemctl is-active --quiet "$unit.timer" 2>/dev/null ||
     systemctl is-active --quiet "$unit.service" 2>/dev/null; then
    echo "[确认失败] 回滚 timer/service 仍处于活动状态。" >&2
    return 1
  fi
  return 0
}
