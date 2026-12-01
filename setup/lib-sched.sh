#!/usr/bin/env bash
# lib-sched.sh — cron 与 watchdog-loop 二选一。调用前先 source lib-paths.sh。
# 有 cron 且 crontab 里有看门狗时，不用本机循环。没有 cron 才启动循环。

watchdog_loop_running() {
  local pidfile pid
  pidfile="$SETUP_DIR/state/watchdog-loop.pid"
  [ -f "$pidfile" ] || return 1
  pid="$(cat "$pidfile" 2>/dev/null || true)"
  [ -n "$pid" ] || return 1
  [ -f "/proc/$pid/cmdline" ] || return 1
  tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -q "[w]atchdog-loop.sh"
}

start_watchdog_loop() {
  watchdog_loop_running && return 0
  mkdir -p "$SETUP_DIR/logs" "$SETUP_DIR/state"
  (
    GROK_BOT_RESTORE_ACTIVE=1 setsid /bin/bash "$SETUP_DIR/watchdog-loop.sh" \
      >>"$SETUP_DIR/logs/watchdog-loop.log" 2>&1 </dev/null &
  ) >/dev/null 2>&1 || return 1
  sleep 1
  watchdog_loop_running
}

stop_watchdog_loop() {
  local pidfile pid
  pidfile="$SETUP_DIR/state/watchdog-loop.pid"
  watchdog_loop_running || return 0
  pid="$(cat "$pidfile" 2>/dev/null || true)"
  [ -n "$pid" ] || return 0
  kill -TERM "$pid" 2>/dev/null || true
}

cron_running() {
  pgrep -x cron >/dev/null 2>&1 && return 0
  pgrep -f "[/]usr/sbin/cron" >/dev/null 2>&1
}

cron_entry_present() {
  command -v crontab >/dev/null 2>&1 || return 1
  crontab -l 2>/dev/null | grep -q "watchdog.sh"
}

scheduler_healthy() {
  if cron_running && cron_entry_present; then
    return 0
  fi
  watchdog_loop_running
}
