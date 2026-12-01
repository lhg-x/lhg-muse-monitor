#!/bin/bash
# box-shell-hook.sh — 被 ~/.bashrc（以及已存在的 ~/.profile）source。
# 不要直接执行。不要在 bashrc 里另写一行后台启动命令。
#
# 2026-11 有一台 Grok Bot 电脑因为启动文件里后台拉起 /workspace/keeper.sh，
# 之后所有命令都无法开始。工作人员确认：Reset 和 Update 会把同一份启动文件恢复回来。
# 所以这个 hook 必须立刻返回：平时只读一个时间戳；真要恢复时，用 setsid 把
# box-init 放进新的会话，调用方 shell 不等它。
#
# 卸下：删掉启动文件里「>>> grok-bot-monitor >>>」到「<<< grok-bot-monitor <<<」之间的行，
# 或在 /workspace/setup 创建 DISABLE_SHELL_HOOK。

if [ "${0##*/}" = "box-shell-hook.sh" ]; then
  echo "这个文件要被 source，不要直接执行。" >&2
  exit 1
fi

_grok_bot_monitor_hook() {
  local setup stamp init log boot now last_boot last_ts age
  setup="${GROK_BOT_SETUP_DIR:-/workspace/setup}"

  if [ -n "${GROK_BOT_RESTORE_ACTIVE:-}" ]; then
    return 0
  fi
  if [ -e "$setup/DISABLE_SHELL_HOOK" ]; then
    return 0
  fi

  stamp="$setup/state/shell-hook-stamp"
  boot="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo noboot)"
  now="$(date +%s 2>/dev/null || echo 0)"

  if [ -f "$stamp" ]; then
    last_boot=""
    last_ts=""
    read -r last_boot last_ts <"$stamp" || true
    if [ "$last_boot" = "$boot" ] && [ -n "$last_ts" ] && [ "$now" -ge "$last_ts" ] 2>/dev/null; then
      age=$((now - last_ts))
      if [ "$age" -lt 900 ]; then
        return 0
      fi
    fi
  fi

  init="$setup/box-init.sh"
  # 入口还没装上就不要写时间戳，下次 shell 还可以再试。
  [ -f "$init" ] || return 0
  mkdir -p "$setup/state" "$setup/logs" 2>/dev/null || return 0
  printf '%s %s\n' "$boot" "$now" >"$stamp.new" 2>/dev/null || return 0
  mv -f "$stamp.new" "$stamp" 2>/dev/null || return 0
  log="$setup/logs/box-init.log"
  # setsid 把恢复放进新会话。外层子 shell 立刻退出，避免命令包装器一直等子进程。
  (
    GROK_BOT_RESTORE_ACTIVE=1 setsid /bin/bash "$init" --caller shell-hook >>"$log" 2>&1 </dev/null &
  ) >/dev/null 2>&1 || true
  return 0
}

_grok_bot_monitor_hook
unset -f _grok_bot_monitor_hook
return 0 2>/dev/null || true
