#!/usr/bin/env bash
# health-check.sh — 给 shell hook、routine 和看门狗用的健康检查。
# 退出码：0=健康；1=需要恢复。调用方只把 0 和 1 当确定结论。
#
# 默认只检查调度器：cron 在跑且 crontab 里有 watchdog.sh，或者（没有可用 cron 时）
# watchdog-loop 在跑。不检查 cf-probe。
# .skip-sshd 存在时不检查 sshd。.skip-hermes 存在时不检查 Hermes，哪怕微信账号文件还在。
set -uo pipefail
export GROK_BOT_RESTORE_ACTIVE=1

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/lib-paths.sh"
# shellcheck disable=SC1091
. "$HERE/lib-sched.sh"

failures=""

if [ ! -f "$SETUP_DIR/.skip-hermes" ]; then
  if compgen -G "$BOX_HOME/.hermes/weixin/accounts/*.json" > /dev/null 2>&1 \
    || compgen -G "$HOME/.hermes/weixin/accounts/*.json" > /dev/null 2>&1; then
    if ! pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1; then
      failures="$failures hermes-gateway"
    fi
  fi
fi
if [ ! -f "$SETUP_DIR/.skip-sshd" ]; then
  if ! pgrep -f "[/]usr/sbin/sshd" >/dev/null 2>&1; then
    failures="$failures sshd"
  fi
fi
if ! scheduler_healthy; then
  failures="$failures scheduler"
fi

if [ -z "$failures" ]; then
  echo "OK: all services healthy"
  exit 0
fi

if ! command -v crontab >/dev/null 2>&1 && ! watchdog_loop_running; then
  echo "REBUILD_DETECTED: missing scheduler; failed:$failures"
  exit 1
fi

echo "DEGRADED: failed:$failures"
exit 1
