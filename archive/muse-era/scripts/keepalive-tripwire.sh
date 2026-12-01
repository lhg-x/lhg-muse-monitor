#!/usr/bin/env bash
# keepalive-tripwire.sh — 沙盒保活轻量探针（hook polling script）。
#
# 设计目标：把"检测"和"恢复"拆开。检测只跑一条 shell（health-check.sh），
# 不启动 LLM worker；健康时 silent，本轮零 token；只在真正需要恢复、
# 或持续失联时 wake，让完整 worker 来处理。
#
# 退出码契约（health-check.sh 实际只返回 0/1）：
# - 退出码 0 → silent "healthy"（健康，零 token，清零计数）
# - 退出码 1 → 立即 wake "restore_needed"（检查已跑出确定性结论，无防抖）
# - 退出码非 0/1（脚本缺失、exec 通道异常等）→ 累计，连续 3 次后 wake "unreachable"
#   （检查没跑起来、立即态未知，防抖窗口约 30 秒）
# 连续失败计数记在 ~/hooks/state/（$HOME 持久化，沙盒重建不丢）。
set -euo pipefail
source "${HATCH_HOOK_RUNTIME:?}"

HOOK_ID="keepalive-tripwire"
STATE_DIR="$HOME/hooks/state"
STATE_FILE="$STATE_DIR/$HOOK_ID.json"
HEALTH_CHECK="$HOME/workspace/setup/health-check.sh"

# 组 payload：jq 失败时退化为最小 JSON，保证任何情况下都能调 silent/wake
build_payload() {
  local rc="$1" n="${2:-0}" d="$3" p
  p="$(jq -n --argjson rc "$rc" --argjson n "$n" --arg d "$d" \
    '{exit_code:$rc, consec_fail:$n, detail:$d}' 2>/dev/null)" \
    || p="$(printf '{"exit_code":%s,"detail":"payload build failed"}' "$rc")"
  printf '%s' "$p"
}

# dry_run 时状态写 /tmp，避免污染真实计数（dry_run 不隔离 state）
if [ "${HATCH_HOOK_DRY_RUN:-0}" = "1" ]; then
  STATE_FILE="/tmp/${HOOK_ID}.dryrun.json"
fi
mkdir -p "$(dirname "$STATE_FILE")"

consec_fail=0
if [ -f "$STATE_FILE" ]; then
  consec_fail="$(jq -r '.consec_fail // 0' "$STATE_FILE" 2>/dev/null || echo 0)"
fi
case "$consec_fail" in '' | *[!0-9]*) consec_fail=0 ;; esac

# 跑健康检查；set +e 接住非零退出码
set +e
detail="$("$HEALTH_CHECK" 2>&1)"
rc=$?
set -e

if [ "$rc" -eq 0 ]; then
  # 健康：清零计数，静默（本轮不唤醒 worker，零 LLM 消耗）
  echo '{"consec_fail":0}' >"$STATE_FILE"
  silent "healthy" '{"exit_code":0}'
elif [ "$rc" -eq 1 ]; then
  # 需要恢复（检查已跑出确定性结论：疑似重建或关键服务挂了）：立即唤醒，无防抖
  echo '{"consec_fail":0}' >"$STATE_FILE"
  wake "restore_needed" "$(build_payload 1 0 "$detail")"
else
  # rc 非 0/1（检查本身没跑起来：脚本缺失、exec 通道异常等）：累计，连续 3 次才唤醒，
  # 避免单次抖动误唤醒一个 worker（10 秒周期下防抖窗口约 30 秒）
  consec_fail=$((consec_fail + 1))
  payload="$(build_payload "$rc" "$consec_fail" "$detail")"
  if [ "$consec_fail" -ge 3 ]; then
    echo '{"consec_fail":0}' >"$STATE_FILE"
    wake "unreachable" "$payload"
  else
    echo "{\"consec_fail\":$consec_fail}" >"$STATE_FILE"
    silent "transient" "$payload"
  fi
fi
