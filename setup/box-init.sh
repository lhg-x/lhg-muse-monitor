#!/bin/bash
# box-init.sh — Grok Bot 电脑上的恢复入口。
# 安装位置：/workspace/setup/box-init.sh
#
# Muse 时代的平台会在每次启动时执行 /home/hatch/init.sh，而且文件必须是 chmod 700。
# Grok Bot 没有这条约定，chmod 不会让平台自动跑这个文件。
# 本脚本只在被调用时运行，调用方是：
#   - ~/.bashrc / 已存在的 ~/.profile 里的 shell hook（有 shell 启动时）
#   - 一个 Grok Bot routine（后盾，会消耗用量）
#   - Enterprise 的 Team Setup Script（电脑启动时，以及运行期间大约每天一次）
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
