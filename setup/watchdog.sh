#!/usr/bin/env bash
# watchdog.sh — 每 1 分钟巡检：cf-probe 探针 / hermes 微信网关 / sshd。
# 挂了就地修复；修不好写日志。设计遵循 awesome-skills/muse-reverse-ssh：
# 原子 mkdir 单实例锁（不用 flock，避免 fd 被子进程继承导致锁死）、
# pgrep 中括号技巧（避免匹配到检查进程自身）、/proc cmdline 校验。
set -uo pipefail

# HOME 加固：若当前 HOME 下找不到 setup 目录但 /home/hatch 下有，
# 说明运行环境异常（如 HOME=/root），纠正后再继续（见 skill 避坑）
if [ ! -d "$HOME/workspace/setup" ] && [ -d /home/hatch/workspace/setup ]; then
  export HOME=/home/hatch
fi

SETUP_DIR="$HOME/workspace/setup"
LOG="$SETUP_DIR/logs/watchdog.log"
LOCKDIR="$SETUP_DIR/.watchdog.lock"
LOG_MAX_BYTES=$((10 * 1024 * 1024))   # 任何日志文件的上限：10MB

# shellcheck disable=SC1091
. "$SETUP_DIR/lib-pkgs.sh" 2>/dev/null || true

export PATH="$HOME/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

log() { echo "[$(date '+%F %T')] $*" >> "$LOG"; }

# --- 日志裁剪：任何日志文件超过 10MB，只保留末尾 10MB ---
# 覆盖本体系所有日志：脚本日志、MAA 日志、Hermes 网关日志、hook 探针日志。
# 用 tail -c 取字节并 sed 丢掉首行（避免留下半行）。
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

# --- 单实例锁（原子 mkdir；目录不会被子进程继承） ---
if ! mkdir "$LOCKDIR" 2>/dev/null; then
  if [ -f "$LOCKDIR/pid" ]; then
    oldpid=$(cat "$LOCKDIR/pid" 2>/dev/null || true)
    if [ -n "$oldpid" ] && [ -f "/proc/$oldpid/cmdline" ] \
       && tr '\0' ' ' < "/proc/$oldpid/cmdline" 2>/dev/null | grep -q "[/]watchdog.sh"; then
      exit 0  # 另一个实例还活着，静默退出
    fi
  fi
  rm -rf "$LOCKDIR"
  mkdir "$LOCKDIR" 2>/dev/null || exit 0  # 抢锁失败就退出
fi
echo $$ > "$LOCKDIR/pid"
trap 'rm -rf "$LOCKDIR"' EXIT

mkdir -p "$SETUP_DIR/logs"

# --- 1. cf-probe 探针 ---
if [ -f /etc/systemd/system/cf-probe.service ]; then
  if ! systemctl is-active -q cf-probe 2>/dev/null; then
    log "cf-probe 未运行，尝试 systemctl restart"
    if systemctl restart cf-probe >>"$LOG" 2>&1; then
      log "cf-probe 重启成功"
    else
      log "cf-probe 重启失败"
    fi
  fi
else
  log "cf-probe 服务文件丢失，执行重装"
  if bash "$SETUP_DIR/run-probe-install.sh" >>"$LOG" 2>&1; then
    log "cf-probe 重装成功"
  else
    log "cf-probe 重装失败"
  fi
fi

# --- 2a. hermes 微信网关：进程活着但连接卡死 ---
# 对应 skill 的 "A live tunnel process does not mean a live tunnel"：
# 只查进程查不出微信 poll 卡死，看日志里 poll error 是否持续超过 5 分钟。
WXLOG="$HOME/.hermes/logs/weixin-gateway.log"
WX_RESTART_TS="$SETUP_DIR/.wx-wedged-restart-ts"
if pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1 && [ -f "$WXLOG" ]; then
  since="$(date -d '10 minutes ago' '+%F %T')"
  mapfile -t wxerrs < <(awk -v since="$since" \
    'index($0,"poll error")>0 && substr($0,1,19)>=since {print substr($0,1,19)}' "$WXLOG" 2>/dev/null)
  if [ "${#wxerrs[@]}" -ge 3 ]; then
    first_ts="${wxerrs[0]}"; last_ts="${wxerrs[$((${#wxerrs[@]}-1))]}"
    if [ "$(date -d "$last_ts" +%s)" -gt "$(( $(date -d "$first_ts" +%s) + 300 ))" ]; then
      # 15 分钟内只因卡死重启一次，避免全网故障时反复重启
      now="$(date +%s)"; last_restart=0
      [ -f "$WX_RESTART_TS" ] && last_restart="$(cat "$WX_RESTART_TS" 2>/dev/null || echo 0)"
      if [ "$((now - last_restart))" -ge 900 ]; then
        log "微信 poll 持续报错超过 5 分钟（$first_ts ~ $last_ts），判定连接卡死，重启网关"
        # 精确 kill：优先 gateway.pid。注意该文件是 JSON（{"pid":123,"kind":"hermes-gateway",...}），
        # 不能直接 cat 当数字用；解析出 pid 后还要校验 /proc/<pid>/cmdline 命中网关进程模式（hermes-agent.*[g]ateway）。
        # 拿不到有效 pid 才枚举 pgrep 命中进程，并排除自身与父进程——
        # 不用 `pkill -f`：一行命令里出现过网关关键字（比如包装它的 bash -c）也会被误杀。
        killed=0
        gpid=""
        if [ -f "$HOME/.hermes/gateway.pid" ]; then
          if command -v jq >/dev/null 2>&1; then
            gpid="$(jq -r '.pid // empty' "$HOME/.hermes/gateway.pid" 2>/dev/null || true)"
          fi
          if [ -z "$gpid" ]; then
            gpid="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("pid",""))' \
              "$HOME/.hermes/gateway.pid" 2>/dev/null || true)"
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
# 进程行有新老两种形态：`hermes gateway run` 与 `python3 -I -c` 包装（cmdline 里是 hermes-agent 路径）。统一用 hermes-agent.*[g]ateway 检测，两种都能命中；[g] 避免自匹配。
if ! pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1; then
  log "hermes gateway 进程丢失，尝试重启"
  if compgen -G "$HOME/.hermes/weixin/accounts/*.json" > /dev/null 2>&1; then
    mkdir -p "$HOME/.hermes/logs"
    nohup hermes gateway run >> "$HOME/.hermes/logs/weixin-gateway.log" 2>&1 &
    sleep 3
    if pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1; then
      log "hermes gateway 重启成功"
    else
      log "hermes gateway 重启后仍无进程"
    fi
  else
    log "无微信账号凭据，跳过网关重启"
  fi
fi

# --- 3. sshd ---
if [ ! -x /usr/sbin/sshd ]; then
  log "sshd 二进制丢失，尝试从离线缓存重装"
  if install_offline_debs "$SETUP_DIR/deb-cache" "$LOG" && [ -x /usr/sbin/sshd ]; then
    log "openssh-server 离线重装成功"
  else
    log "离线重装失败，回退到 apt"
    apt-get install -y openssh-server >>"$LOG" 2>&1 || log "openssh-server 安装失败"
  fi
fi
if [ -x /usr/sbin/sshd ]; then
  mkdir -p /run/sshd
  chown root:root /run/sshd; chmod 755 /run/sshd
  [ -f /etc/ssh/ssh_host_rsa_key ] || ssh-keygen -A >>"$LOG" 2>&1
  if ! pgrep -f "[/]usr/sbin/sshd" >/dev/null 2>&1; then
    log "sshd 未运行，尝试启动"
    if /usr/sbin/sshd >>"$LOG" 2>&1; then
      # 刚启动完立即检查在负载高时可能误判，重试 3 次 × 2 秒（见 skill 避坑）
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
else
  log "sshd 二进制仍缺失，本次跳过"
fi

# --- 4. 日志裁剪：把所有日志压回 10MB 以内 ---
for f in "$LOG" \
         "$HOME/.hermes/logs/weixin-gateway.log" \
         "$HOME/workspace/muse-guardian/MuseAutoApprove"/log/*.ndjson \
         "$HOME/workspace/muse-guardian/MuseAutoApprove"/log/muse-console.log \
         "$HOME/hooks/logs"/*.jsonl \
         "$SETUP_DIR/logs"/*.log; do
  trim_log_file "$f"
done

# --- 5. MuseAutoApprove（muse.ai 外联审批自动批准）---
# 策略：默认 A（永久允许）；用户选了 B 就把 --always --fallback-once 换成 --decision allow_once
# 注意：MUSE_PROXY 必须从当前环境动态读（代理密码会轮换，不能写死）
MUSE_APP="$HOME/workspace/muse-guardian/MuseAutoApprove"
MUSE_DLOG="$MUSE_APP/log/daemon-log.ndjson"
if [ -f "$MUSE_APP/muse-daemon.cjs" ] && [ ! -e "$MUSE_APP/data/muse-daemon.stop" ]; then
  if pgrep -f "[m]use-daemon.cjs" >/dev/null 2>&1; then
    # 可选加固：进程在但日志 15 分钟没动 → 判卡死，杀掉让下一轮重启
    last_ts="$(tail -n 5 "$MUSE_DLOG" 2>/dev/null | grep -o '"ts":[0-9]*' | tail -1 | cut -d: -f2)"
    if [ -n "$last_ts" ] && [ "$(( $(date +%s) * 1000 - last_ts ))" -gt 900000 ]; then
      pid="$(cat "$MUSE_APP/data/muse-daemon.pid" 2>/dev/null || true)"
      if [ -n "$pid" ] && tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q "[m]use-daemon.cjs"; then
        kill -TERM "$pid" 2>/dev/null || true
        log "MuseAutoApprove 日志停滞 15 分钟，已 TERM pid=$pid（下一轮重启）"
      fi
    fi
  else
    # 预检：无凭据且无有效会话时不白试（--check 0=可启动 / 2=不可）
    if (cd "$MUSE_APP" && node muse-daemon.cjs --check >/dev/null 2>&1); then
      mkdir -p "$MUSE_APP/log"
      (cd "$MUSE_APP" && MUSE_PROXY="${https_proxy:-}" nohup node muse-daemon.cjs --loop 10000 --always --fallback-once >> log/muse-console.log 2>&1 &)
      sleep 3
      if pgrep -f "[m]use-daemon.cjs" >/dev/null 2>&1; then log "MuseAutoApprove 拉起成功"; else log "MuseAutoApprove 拉起失败（看 $MUSE_APP/log/muse-console.log）"; fi
    else
      log "MuseAutoApprove 预检未过（缺凭据且无有效会话），跳过"
    fi
  fi
fi

log "巡检完成"
