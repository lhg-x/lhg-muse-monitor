#!/usr/bin/env bash
# watchdog.sh — 大约每分钟巡检：cf-probe、hermes（若已配置）、sshd（若未跳过）。
# 调度来自 cron，或来自 watchdog-loop.sh。修不好就写日志。
# 单实例用原子 mkdir，不用 flock，避免描述符被子进程继承。
set -uo pipefail
export GROK_BOT_RESTORE_ACTIVE=1

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/lib-paths.sh"
# shellcheck disable=SC1091
. "$HERE/lib-probe.sh"
# shellcheck disable=SC1091
. "$HERE/lib-pkgs.sh"

LOG="$SETUP_DIR/logs/watchdog.log"
LOCKDIR="$SETUP_DIR/.watchdog.lock"
LOG_MAX_BYTES=$((10 * 1024 * 1024))

export PATH="$BOX_HOME/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

mkdir -p "$SETUP_DIR/logs"
log() { echo "[$(date '+%F %T')] $*" >> "$LOG"; }

trim_log_file() {
  local f="$1" sz tmp
  [ -f "$f" ] || return 0
  sz="$(stat -c %s "$f" 2>/dev/null || echo 0)"
  [ "$sz" -gt "$LOG_MAX_BYTES" ] || return 0
  tmp="${f}.trim.$$"
  if tail -c "$LOG_MAX_BYTES" "$f" | sed '1d' > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$f"
    log "日志已裁剪至 10MB：$f"
  else
    rm -f "$tmp"
  fi
}

if ! mkdir "$LOCKDIR" 2>/dev/null; then
  if [ -f "$LOCKDIR/pid" ]; then
    oldpid=$(cat "$LOCKDIR/pid" 2>/dev/null || true)
    if [ -n "$oldpid" ] && [ -f "/proc/$oldpid/cmdline" ] \
       && tr '\0' ' ' < "/proc/$oldpid/cmdline" 2>/dev/null | grep -q "[/]watchdog.sh"; then
      exit 0
    fi
  fi
  rm -rf "$LOCKDIR"
  mkdir "$LOCKDIR" 2>/dev/null || exit 0
fi
echo $$ > "$LOCKDIR/pid"
trap 'rm -rf "$LOCKDIR"' EXIT

# --- 1. cf-probe ---
if ! probe_running; then
  log "cf-probe 未运行，尝试拉起"
  if ensure_probe; then
    log "cf-probe 已拉起"
  else
    log "拉起失败，执行重装"
    if bash "$SETUP_DIR/run-probe-install.sh" >>"$LOG" 2>&1; then
      log "cf-probe 重装成功"
    else
      log "cf-probe 重装失败"
    fi
  fi
fi

bash "$SETUP_DIR/refresh-probe-proxy.sh" >>"$LOG" 2>&1 || true
if ! probe_running; then
  ensure_probe >>"$LOG" 2>&1 || log "代理刷新后 cf-probe 未恢复"
fi

# --- 2a. hermes 微信网关：进程活着但连接卡死 ---
WXLOG="$BOX_HOME/.hermes/logs/weixin-gateway.log"
WX_RESTART_TS="$SETUP_DIR/.wx-wedged-restart-ts"
if pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1 && [ -f "$WXLOG" ]; then
  since="$(date -d '10 minutes ago' '+%F %T')"
  mapfile -t wxerrs < <(awk -v since="$since" \
    'index($0,"poll error")>0 && substr($0,1,19)>=since {print substr($0,1,19)}' "$WXLOG" 2>/dev/null)
  if [ "${#wxerrs[@]}" -ge 3 ]; then
    first_ts="${wxerrs[0]}"; last_ts="${wxerrs[$((${#wxerrs[@]}-1))]}"
    if [ "$(date -d "$last_ts" +%s)" -gt "$(( $(date -d "$first_ts" +%s) + 300 ))" ]; then
      now="$(date +%s)"; last_restart=0
      [ -f "$WX_RESTART_TS" ] && last_restart="$(cat "$WX_RESTART_TS" 2>/dev/null || echo 0)"
      if [ "$((now - last_restart))" -ge 900 ]; then
        log "微信 poll 持续报错超过 5 分钟（$first_ts ~ $last_ts），判定连接卡死，重启网关"
        killed=0
        gpid=""
        if [ -f "$BOX_HOME/.hermes/gateway.pid" ]; then
          if command -v jq >/dev/null 2>&1; then
            gpid="$(jq -r '.pid // empty' "$BOX_HOME/.hermes/gateway.pid" 2>/dev/null || true)"
          fi
          if [ -z "$gpid" ]; then
            gpid="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("pid",""))' \
              "$BOX_HOME/.hermes/gateway.pid" 2>/dev/null || true)"
          fi
          if [ -n "$gpid" ] && [ -f "/proc/$gpid/cmdline" ] \
             && tr '\0' ' ' < "/proc/$gpid/cmdline" 2>/dev/null | grep -q "hermes-agent.*[g]ateway"; then
            kill -TERM "$gpid" 2>/dev/null && killed=1
            for _ in 1 2 3 4 5 6 7 8 9 10; do
              kill -0 "$gpid" 2>/dev/null || break
              sleep 1
            done
            if kill -0 "$gpid" 2>/dev/null; then
              kill -KILL "$gpid" 2>/dev/null || true
              sleep 1
            fi
          fi
        fi
        if [ "$killed" = 0 ]; then
          for p in $(pgrep -f "hermes-agent.*[g]ateway" 2>/dev/null); do
            [ "$p" = "$$" ] && continue
            [ "$p" = "$PPID" ] && continue
            kill -TERM "$p" 2>/dev/null || true
          done
        fi
        echo "$now" > "$WX_RESTART_TS"
        sleep 3
      else
        log "微信 poll 持续报错，但 15 分钟内已重启过，跳过"
      fi
    fi
  fi
  unset wxerrs
fi

# --- 2b. hermes 微信网关：进程缺失则重启 ---
if ! pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1; then
  if compgen -G "$BOX_HOME/.hermes/weixin/accounts/*.json" > /dev/null 2>&1; then
    log "hermes gateway 进程丢失，尝试重启"
    mkdir -p "$BOX_HOME/.hermes/logs"
    (
      GROK_BOT_RESTORE_ACTIVE=1 setsid nohup hermes gateway run >> "$BOX_HOME/.hermes/logs/weixin-gateway.log" 2>&1 &
    ) >/dev/null 2>&1 || true
    sleep 3
    if pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1; then
      log "hermes gateway 重启成功"
    else
      log "hermes gateway 重启后仍无进程"
    fi
  fi
fi

# --- 3. sshd ---
if [ -f "$SETUP_DIR/.skip-sshd" ]; then
  :
elif [ ! -x /usr/sbin/sshd ]; then
  log "sshd 二进制丢失，尝试从离线缓存重装"
  if install_offline_debs "$SETUP_DIR/deb-cache" "$LOG" && [ -x /usr/sbin/sshd ]; then
    log "openssh-server 离线重装成功"
  else
    log "离线重装失败，回退到 apt"
    write_apt_proxy_conf
    as_root apt-get install -y openssh-server >>"$LOG" 2>&1 || log "openssh-server 安装失败"
  fi
fi
if [ ! -f "$SETUP_DIR/.skip-sshd" ] && [ -x /usr/sbin/sshd ]; then
  as_root mkdir -p /run/sshd
  as_root chown root:root /run/sshd
  as_root chmod 755 /run/sshd
  [ -f /etc/ssh/ssh_host_rsa_key ] || as_root ssh-keygen -A >>"$LOG" 2>&1 || true
  if ! pgrep -f "[/]usr/sbin/sshd" >/dev/null 2>&1; then
    log "sshd 未运行，尝试启动"
    if as_root /usr/sbin/sshd >>"$LOG" 2>&1; then
      ok=0
      for i in 1 2 3; do
        sleep 2
        if pgrep -f "[/]usr/sbin/sshd" >/dev/null 2>&1; then ok=1; break; fi
      done
      [ "$ok" = 1 ] && log "sshd 启动成功" || log "sshd 启动后仍无进程（3 次重试）"
    else
      log "sshd 启动失败"
    fi
  fi
fi

# --- 4. 日志裁剪 ---
MUSE_APP=""
for c in /workspace/muse-guardian/MuseAutoApprove "$BOX_HOME/workspace/muse-guardian/MuseAutoApprove"; do
  if [ -d "$c/log" ]; then MUSE_APP="$c"; break; fi
done
for f in "$LOG" \
         "$BOX_HOME/.hermes/logs/weixin-gateway.log" \
         ${MUSE_APP:+"$MUSE_APP"/log/*.ndjson} \
         ${MUSE_APP:+"$MUSE_APP"/log/muse-console.log} \
         "$BOX_HOME/hooks/logs"/*.jsonl \
         "$SETUP_DIR/logs"/*.log; do
  trim_log_file "$f"
done

# --- 5. MuseAutoApprove（仅在显式启用时）---
if [ -f "$SETUP_DIR/.enable-muse-autoapprove" ] && [ -n "$MUSE_APP" ] && [ -f "$MUSE_APP/muse-daemon.cjs" ] \
   && [ ! -e "$MUSE_APP/data/muse-daemon.stop" ]; then
  MUSE_DLOG="$MUSE_APP/log/daemon-log.ndjson"
  if pgrep -f "[m]use-daemon.cjs" >/dev/null 2>&1; then
    last_ts="$(tail -n 5 "$MUSE_DLOG" 2>/dev/null | grep -o '"ts":[0-9]*' | tail -1 | cut -d: -f2)"
    if [ -n "$last_ts" ] && [ "$(( $(date +%s) * 1000 - last_ts ))" -gt 900000 ]; then
      pid="$(cat "$MUSE_APP/data/muse-daemon.pid" 2>/dev/null || true)"
      if [ -n "$pid" ] && tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q "[m]use-daemon.cjs"; then
        kill -TERM "$pid" 2>/dev/null || true
        log "MuseAutoApprove 日志停滞 15 分钟，已 TERM pid=$pid（下一轮重启）"
      fi
    fi
  else
    if (cd "$MUSE_APP" && node muse-daemon.cjs --check >/dev/null 2>&1); then
      mkdir -p "$MUSE_APP/log"
      (
        cd "$MUSE_APP" && GROK_BOT_RESTORE_ACTIVE=1 MUSE_PROXY="${https_proxy:-}" \
          setsid nohup node muse-daemon.cjs --loop 10000 --always --fallback-once >> log/muse-console.log 2>&1 &
      ) >/dev/null 2>&1 || true
      sleep 3
      if pgrep -f "[m]use-daemon.cjs" >/dev/null 2>&1; then
        log "MuseAutoApprove 拉起成功"
      else
        log "MuseAutoApprove 拉起失败（看 $MUSE_APP/log/muse-console.log）"
      fi
    else
      log "MuseAutoApprove 预检未过（缺凭据且无有效会话），跳过"
    fi
  fi
fi

log "巡检完成"
