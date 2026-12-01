#!/usr/bin/env bash
# lib-probe.sh — cf-probe 与本机调度器的状态判断。调用前先 source lib-paths.sh。
#
# cf-probe 上游（huilang-me/cfsm-agent）会按系统注册 systemd / OpenRC / procd，
# 没有服务管理器时自己转入后台。Grok Bot 的电脑没有被官方文档保证带 systemd：
# 有在真机上核对过的记录说 PID 1 是 tini，默认没有 systemd 和 cron。
# 所以这里先看进程是否活着，systemd 只在 /run/systemd/system 存在时才调用，
# 避免在没有 systemd 的机器上卡住。

systemd_running() {
  [ -d /run/systemd/system ]
}

probe_bin() {
  local b
  for b in /usr/local/bin/cf-probe /usr/bin/cf-probe "${HOME:-}/.cf-probe/bin/cf-probe" "$BOX_HOME/.cf-probe/bin/cf-probe"; do
    if [ -n "$b" ] && [ -x "$b" ]; then
      printf '%s\n' "$b"
      return 0
    fi
  done
  return 1
}

probe_conf() {
  local c
  for c in /etc/config/cf-probe/config.conf "${HOME:-}/.cf-probe/config.conf" "$BOX_HOME/.cf-probe/config.conf"; do
    if [ -n "$c" ] && [ -f "$c" ]; then
      printf '%s\n' "$c"
      return 0
    fi
  done
  return 1
}

probe_running() {
  if systemd_running; then
    if systemctl is-active -q cf-probe 2>/dev/null; then
      return 0
    fi
    if systemctl --user is-active -q cf-probe 2>/dev/null; then
      return 0
    fi
  fi
  pgrep -x cf-probe >/dev/null 2>&1
}

start_probe_process() {
  local bin conf log
  bin="$(probe_bin)" || return 1
  conf=""
  conf="$(probe_conf 2>/dev/null || true)"
  log="$SETUP_DIR/logs/cf-probe.log"
  mkdir -p "$SETUP_DIR/logs"
  if [ -n "$conf" ]; then
    (
      GROK_BOT_RESTORE_ACTIVE=1 setsid "$bin" run -config "$conf" >>"$log" 2>&1 </dev/null &
    ) >/dev/null 2>&1 || return 1
  else
    (
      GROK_BOT_RESTORE_ACTIVE=1 setsid "$bin" run >>"$log" 2>&1 </dev/null &
    ) >/dev/null 2>&1 || return 1
  fi
  sleep 1
  probe_running
}

ensure_probe() {
  probe_running && return 0
  if systemd_running && { [ -f /etc/systemd/system/cf-probe.service ] || systemctl cat cf-probe >/dev/null 2>&1; }; then
    if as_root systemctl restart cf-probe >/dev/null 2>&1; then
      probe_running && return 0
    fi
  fi
  if systemd_running && systemctl --user cat cf-probe >/dev/null 2>&1; then
    if systemctl --user restart cf-probe >/dev/null 2>&1; then
      probe_running && return 0
    fi
  fi
  start_probe_process
}

restart_probe() {
  if systemd_running && systemctl cat cf-probe >/dev/null 2>&1; then
    as_root systemctl restart cf-probe >/dev/null 2>&1 || true
    return 0
  fi
  if systemd_running && systemctl --user cat cf-probe >/dev/null 2>&1; then
    systemctl --user restart cf-probe >/dev/null 2>&1 || true
    return 0
  fi
  if pgrep -x cf-probe >/dev/null 2>&1; then
    pkill -x cf-probe >/dev/null 2>&1 || true
    sleep 1
  fi
  start_probe_process || true
}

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
