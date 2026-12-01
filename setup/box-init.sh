#!/bin/bash
# box-init.sh — Grok Bot 电脑上的恢复入口。
# 安装位置：/workspace/setup/box-init.sh
# 平台不会因为某个固定路径或 chmod 就自动执行它。
# 调用方：~/.bashrc 里的 shell hook、Grok Bot routine、可选的 Enterprise Team Setup Script。
set -uo pipefail
export GROK_BOT_RESTORE_ACTIVE=1

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/lib-paths.sh"

caller="manual"
if [ "${1:-}" = "--caller" ] && [ -n "${2:-}" ]; then
  caller="$2"
fi

mkdir -p "$SETUP_DIR/logs"
LOG="$SETUP_DIR/logs/box-init.log"
RESTORE="$SETUP_DIR/restore-all.sh"
HEALTH="$SETUP_DIR/health-check.sh"

printf '\n[%s] box-init start caller=%s\n' "$(date -Is 2>/dev/null || date)" "$caller" >>"$LOG"

if [ ! -f "$RESTORE" ]; then
  echo "ERROR: $RESTORE 缺失" | tee -a "$LOG" >&2
  exit 1
fi

bash "$RESTORE" >>"$LOG" 2>&1 || true

rc=0
if [ -f "$HEALTH" ]; then
  bash "$HEALTH" >>"$LOG" 2>&1 || rc=$?
else
  echo "ERROR: $HEALTH 缺失" >>"$LOG"
  rc=1
fi
printf '[%s] box-init health_exit=%s\n' "$(date -Is 2>/dev/null || date)" "$rc" >>"$LOG"
echo "health_exit=$rc"
exit "$rc"
