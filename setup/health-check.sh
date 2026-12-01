#!/usr/bin/env bash
# health-check.sh — 给 shell hook、routine 和看门狗用的健康检查。
# 退出码：0=健康；1=需要恢复。调用方只把 0 和 1 当确定结论。
#
# 检查项：
#   1. cf-probe 在跑（systemd active，或进程名 cf-probe）
#   2. 配置过微信账号时，hermes 网关进程还在
#   3. 没有 .skip-sshd 时，sshd 在跑
#   4. cron 里有看门狗且 cron 在跑，或者 watchdog-loop 在跑
set -uo pipefail
export GROK_BOT_RESTORE_ACTIVE=1

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/lib-paths.sh"
# shellcheck disable=SC1091
. "$HERE/lib-probe.sh"

failures=""

if ! probe_running; then
  failures="$failures cf-probe"
fi
if compgen -G "$BOX_HOME/.hermes/weixin/accounts/*.json" > /dev/null 2>&1 \
  || compgen -G "$HOME/.hermes/weixin/accounts/*.json" > /dev/null 2>&1; then
  if ! pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1; then
    failures="$failures hermes-gateway"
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

missing_base=0
if ! probe_bin >/dev/null 2>&1; then
  missing_base=1
fi
if [ ! -f "$SETUP_DIR/.skip-sshd" ] && [ ! -x /usr/sbin/sshd ]; then
  missing_base=1
fi
if ! command -v crontab >/dev/null 2>&1 && ! watchdog_loop_running; then
  missing_base=1
fi
if [ "$missing_base" = 1 ]; then
  echo "REBUILD_DETECTED: missing base binaries; failed:$failures"
  exit 1
fi

echo "DEGRADED: failed:$failures"
exit 1
