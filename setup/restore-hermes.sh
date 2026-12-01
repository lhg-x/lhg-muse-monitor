#!/usr/bin/env bash
# restore-hermes.sh — 电脑更新后恢复 Hermes Agent（幂等，可反复跑）。
#
# 原理：Hermes 的程序和数据在家目录（~/.hermes、~/.local/bin）。
# 电脑更新会清掉已安装的系统包；家目录和 /workspace 里已保存的文件会回来。
# node_modules 这类依赖目录不会被保存。缺二进制时重跑安装脚本。
#
# 三条硬规则（2026-09-26 实测踩过，违反必然导致微信全链路静默失败）：
#  1. 健康时【完全跳过 installer】。installer 的 post-build maintenance 会动
#     ~/.hermes/state.db；网关正在运行、句柄在 state.db 上时被换掉文件，
#     网关会抛 StateDbReplacedError 并拒绝一切写入（=所有微信回复失败）。
#     所以：hermes 可用 且 数据完好 → 什么都不做，只确保网关在跑。
#  2. 真正要动东西（缺 hermes / 缺数据）时，先【安全停网关】再动手，做完重新启动。
#     停网关优先用 gateway.pid 里的 pid（该文件是 JSON，不是裸数字），
#     校验 /proc/<pid>/cmdline 命中网关进程模式（hermes-agent.*[g]ateway）才 kill；拿不到就枚举
#     pgrep 命中的进程（排除自身与父进程），绝不用 `pkill -f` 一把梭。
#  3. 账号判断必须用 `compgen -G`：`[ -f dir/*.json ]` 在匹配到多个文件时
#     报 "too many arguments" 恒为假，症状就是"重建后网关起不来"。
#
# 退出码：0=一切就绪；1=有步骤失败（日志里能看到是哪一步）。
set -uo pipefail

# 允许测试夹具覆盖。生产路径由 lib-paths.sh 解析：Grok Bot 上是 /workspace/setup。
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/lib-paths.sh"
export HOME="$BOX_HOME"
SETUP_DIR="${HERMES_SETUP_DIR:-$SETUP_DIR}"
SAVED="$SETUP_DIR/hermes-install.sh"
LATEST="$SETUP_DIR/hermes-install.latest.sh"
if [ -d /workspace/backups/hermes-home ]; then
  BACKUP=/workspace/backups/hermes-home
elif [ -d "$BOX_HOME/workspace/backups/hermes-home" ]; then
  BACKUP="$BOX_HOME/workspace/backups/hermes-home"
else
  BACKUP="$BACKUP_ROOT/hermes-home"
fi
INSTALL_URL="https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh"
GWLOG="$HOME/.hermes/logs/weixin-gateway.log"

export PATH="$HOME/.local/bin:$PATH"

log() { echo "[restore-hermes] $*"; }
rc=0

# --- 读 gateway.pid（JSON 格式：{"pid": 12345, "kind": "hermes-gateway", ...}） ---
gateway_pid() {
  local f="$HOME/.hermes/gateway.pid" p=""
  [ -f "$f" ] || return 0
  if command -v jq >/dev/null 2>&1; then
    p="$(jq -r '.pid // empty' "$f" 2>/dev/null || true)"
  fi
  if [ -z "$p" ]; then
    p="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("pid",""))' "$f" 2>/dev/null || true)"
  fi
  [ -n "$p" ] && printf '%s' "$p"
  return 0
}

# --- 停网关：只杀真的是网关的进程 ---
stop_gateway() {
  local pid mypid ppid_ pids p waited ok
  mypid=$$
  ppid_="$PPID"
  pid="$(gateway_pid)"
  if [ -n "$pid" ] && [ -f "/proc/$pid/cmdline" ] \
     && tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q "hermes-agent.*[g]ateway"; then
    log "按 gateway.pid 精确停网关 pid=$pid"
    kill -TERM "$pid" 2>/dev/null || true
    waited=0
    while [ "$waited" -lt 30 ]; do
      kill -0 "$pid" 2>/dev/null || break
      sleep 1; waited=$((waited + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
      log "WARN 网关 ${waited}s 未退出，SIGKILL pid=$pid"
      kill -KILL "$pid" 2>/dev/null || true
      sleep 2
    fi
    kill -0 "$pid" 2>/dev/null && { log "ERROR 网关仍在运行"; return 1; }
    log "网关已停止"
    return 0
  fi
  # pidfile 不可用：枚举命中进程（排除自身和父进程，避免误杀调用者）
  pids=""
  for p in $(pgrep -f "hermes-agent.*[g]ateway" 2>/dev/null || true); do
    [ "$p" = "$mypid" ] && continue
    [ "$p" = "$ppid_" ] && continue
    pids="$pids $p"
  done
  [ -n "$pids" ] || { log "网关未在运行，无需停"; return 0; }
  log "pidfile 不可用，按 pgrep 命中停止:$pids"
  # shellcheck disable=SC2086
  kill -TERM $pids 2>/dev/null || true
  waited=0; ok=0
  while [ "$waited" -lt 30 ]; do
    ok=1
    for p in $pids; do
      kill -0 "$p" 2>/dev/null && ok=0
    done
    [ "$ok" = 1 ] && break
    sleep 1; waited=$((waited + 1))
  done
  if [ "$ok" = 0 ]; then
    log "WARN 仍有网关进程未退出，SIGKILL 剩余进程"
    for p in $pids; do kill -0 "$p" 2>/dev/null && kill -KILL "$p" 2>/dev/null || true; done
    sleep 2
  fi
  for p in $pids; do
    kill -0 "$p" 2>/dev/null && { log "ERROR 网关进程 $p 仍在运行"; return 1; }
  done
  log "网关已停止"
  return 0
}

# --- 启动网关：没在跑才启动（避免双实例） ---
start_gateway_if_needed() {
  if pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1; then
    log "微信网关已在运行，无需启动"
    return 0
  fi
  if compgen -G "$HOME/.hermes/weixin/accounts/*.json" > /dev/null 2>&1; then
    mkdir -p "$HOME/.hermes/logs"
    nohup hermes gateway run >> "$GWLOG" 2>&1 &
    sleep 3
    if pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1; then
      log "微信网关已启动"
      return 0
    fi
    log "ERROR 网关启动后仍无进程，看 $GWLOG"
    return 1
  fi
  log "无微信账号凭据，跳过网关启动"
  return 0
}

# --- 安装/升级 hermes（只在真的需要时调用） ---
install_hermes() {
  local install_sh=""
  if curl -fsSL "$INSTALL_URL" -o "$LATEST" 2>/dev/null; then
    install_sh="$LATEST"
    cp "$LATEST" "$SAVED"
    log "使用最新官方安装脚本（已更新本地缓存 $SAVED）"
  elif [ -f "$SAVED" ]; then
    install_sh="$SAVED"
    log "WARN 无法下载最新安装脚本，使用本地缓存 $SAVED"
  else
    log "ERROR 安装脚本不可用（无网且无本地缓存），无法安装 hermes"
    return 1
  fi
  if bash "$install_sh" --non-interactive --skip-browser; then
    export PATH="$HOME/.local/bin:$PATH"
    hermes --version || log "WARN hermes --version 返回非 0"
    log "hermes 安装/升级完成"
    return 0
  fi
  log "ERROR 安装脚本执行失败"
  return 1
}

# --- 从备份恢复用户数据（只在数据缺失时调用；调用方必须已停网关） ---
restore_user_data() {
  if [ ! -d "$BACKUP" ]; then
    log "ERROR ~/.hermes 数据缺失，且没有备份目录 $BACKUP"
    return 1
  fi
  if command -v rsync >/dev/null 2>&1; then
    rsync -a "$BACKUP/" "$HOME/.hermes/"
  else
    cp -a "$BACKUP/." "$HOME/.hermes/"
  fi
  chmod 600 "$HOME/.hermes/.env" 2>/dev/null || true
  log "用户数据已从备份恢复"
  return 0
}

# ============================ 主流程 ============================

hermes_ok=0
if command -v hermes >/dev/null 2>&1 && hermes --version >/dev/null 2>&1; then
  hermes_ok=1
fi
data_ok=0
if [ -f "$HOME/.hermes/config.yaml" ] && [ -f "$HOME/.hermes/state.db" ]; then
  data_ok=1
fi
gw_running=0
pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1 && gw_running=1
log "检查：hermes_ok=$hermes_ok data_ok=$data_ok gateway_running=$gw_running"

if [ "$hermes_ok" = 1 ] && [ "$data_ok" = 1 ]; then
  log "hermes 与用户数据都完好：跳过 installer 与数据恢复（不动 state.db）"
else
  # 有活要干：先确认网关停干净
  if [ "$gw_running" = 1 ]; then
    stop_gateway || { log "ERROR 网关未能停干净，为避免 state.db 被换掉，本次中止"; exit 1; }
  fi
  if [ "$hermes_ok" = 0 ]; then
    install_hermes || rc=1
  fi
  if [ "$data_ok" = 0 ]; then
    restore_user_data || rc=1
  fi
fi

start_gateway_if_needed || rc=1

if [ "$rc" = 0 ]; then
  echo "OK: hermes 已就绪"
else
  echo "FAIL: hermes 恢复未完成，详见上面的 [restore-hermes] 日志" >&2
fi
exit "$rc"
