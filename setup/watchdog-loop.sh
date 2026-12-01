#!/usr/bin/env bash
# watchdog-loop.sh — 没有 cron 时的本机调度。每 60 秒跑一次 watchdog.sh。
# 电脑休眠时这个循环会一起停。它不能阻止休眠，只在电脑醒着的时候替 cron。
set -uo pipefail
export GROK_BOT_RESTORE_ACTIVE=1

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/lib-paths.sh"

mkdir -p "$SETUP_DIR/state" "$SETUP_DIR/logs"
LOCKDIR="$SETUP_DIR/.watchdog-loop.lock"
PIDFILE="$SETUP_DIR/state/watchdog-loop.pid"

if ! mkdir "$LOCKDIR" 2>/dev/null; then
  if [ -f "$LOCKDIR/pid" ]; then
    oldpid="$(cat "$LOCKDIR/pid" 2>/dev/null || true)"
    if [ -n "$oldpid" ] && [ -f "/proc/$oldpid/cmdline" ] \
      && tr '\0' ' ' <"/proc/$oldpid/cmdline" 2>/dev/null | grep -q "[w]atchdog-loop.sh"; then
      exit 0
    fi
  fi
  rm -rf "$LOCKDIR"
  mkdir "$LOCKDIR" 2>/dev/null || exit 0
fi
echo $$ >"$LOCKDIR/pid"
echo $$ >"$PIDFILE"
trap 'rm -rf "$LOCKDIR"; rm -f "$PIDFILE"' EXIT

while true; do
  bash "$SETUP_DIR/watchdog.sh" >>"$SETUP_DIR/logs/watchdog-loop.log" 2>&1 || true
  sleep 60
done
