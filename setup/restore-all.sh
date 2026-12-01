#!/usr/bin/env bash
# restore-all.sh — 电脑被更新、Recover 或 Reset 之后的一键恢复（幂等）。
#   基础包(cron/openssh，优先离线缓存) → hermes（可跳过）→ cf-probe
#   → cron 或本机循环 → sshd（可跳过）→ 看门狗
# 锁用原子 mkdir。不要用 flock 包住整个脚本，避免描述符被子进程继承。
set -uo pipefail
export GROK_BOT_RESTORE_ACTIVE=1

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/lib-paths.sh"
# shellcheck disable=SC1091
. "$HERE/lib-probe.sh"
# shellcheck disable=SC1091
. "$HERE/lib-pkgs.sh"

LOG="$SETUP_DIR/logs/restore.log"
LOCKDIR="$SETUP_DIR/.restore.lock"
MAX_RESTORE_SEC=1200

export PATH="$BOX_HOME/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"
export DEBIAN_FRONTEND=noninteractive

mkdir -p "$SETUP_DIR/logs"
log() { echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

if ! mkdir "$LOCKDIR" 2>/dev/null; then
  if [ -f "$LOCKDIR/pid" ] && [ -f "$LOCKDIR/started" ]; then
    oldpid=$(cat "$LOCKDIR/pid" 2>/dev/null || true)
    started=$(cat "$LOCKDIR/started" 2>/dev/null || echo 0)
    now=$(date +%s)
    alive=0
    if [ -n "$oldpid" ] && [ -f "/proc/$oldpid/cmdline" ] \
       && tr '\0' ' ' < "/proc/$oldpid/cmdline" 2>/dev/null | grep -q "[/]restore-all.sh"; then
      alive=1
    fi
    if [ "$alive" = 1 ] && [ $((now - started)) -lt "$MAX_RESTORE_SEC" ]; then
      log "已有恢复在进行中，本次退出"
      exit 0
    fi
    log "检测到 stale 锁（pid=$oldpid），回收后继续"
  fi
  rm -rf "$LOCKDIR"
  mkdir "$LOCKDIR" 2>/dev/null || { log "抢锁失败，退出"; exit 0; }
fi
echo $$ > "$LOCKDIR/pid"
date +%s > "$LOCKDIR/started"
trap 'rm -rf "$LOCKDIR"' EXIT

log "===== 开始恢复 SETUP_DIR=$SETUP_DIR ====="

for i in $(seq 1 20); do
  if ! dpkg_lock_held; then
    break
  fi
  log "apt/dpkg 锁被占用，等待 30s ($i/20)"
  sleep 30
done

need_pkgs=0
[ -x /usr/bin/crontab ] || need_pkgs=1
if [ ! -f "$SETUP_DIR/.skip-sshd" ] && [ ! -x /usr/sbin/sshd ]; then
  need_pkgs=1
fi
if [ "$need_pkgs" = 1 ]; then
  log "安装基础包（优先离线缓存）"
  install_offline_debs "$SETUP_DIR/deb-cache" "$LOG" || true
  base_ok=1
  [ -x /usr/bin/crontab ] || base_ok=0
  if [ ! -f "$SETUP_DIR/.skip-sshd" ] && [ ! -x /usr/sbin/sshd ]; then
    base_ok=0
  fi
  if [ "$base_ok" = 1 ]; then
    log "基础包已就位"
  else
    log "离线缓存不可用或不完整，回退 apt"
    write_apt_proxy_conf
    if as_root apt-get update -qq >>"$LOG" 2>&1 \
      && as_root apt-get install -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
           cron openssh-server >>"$LOG" 2>&1; then
      log "apt 安装基础包完成"
    else
      log "WARN: apt 安装基础包失败（没有 root / 免密 sudo，或软件源不可用）"
    fi
  fi
else
  log "基础包已存在，跳过"
fi

if [ -f "$SETUP_DIR/.skip-hermes" ]; then
  log "跳过 hermes（.skip-hermes）"
else
  log "恢复 hermes"
  bash "$SETUP_DIR/restore-hermes.sh" >>"$LOG" 2>&1 && log "hermes 恢复完成" || log "WARN: hermes 恢复失败"
fi

log "安装 cf-probe"
bash "$SETUP_DIR/run-probe-install.sh" >>"$LOG" 2>&1 && log "cf-probe 安装完成" || log "WARN: cf-probe 安装失败"
if ! probe_running; then
  ensure_probe && log "cf-probe 进程已拉起" || log "WARN: cf-probe 仍未运行"
fi

# MuseAutoApprove 只连 Muse/hatch 网关。Grok Bot 的审批是 Auto-review，没有同一套接口。
# 默认不启动。只有显式放了 .enable-muse-autoapprove 才沿用旧逻辑。
MUSE_APP=""
for c in \
  /workspace/muse-guardian/MuseAutoApprove \
  "$BOX_HOME/workspace/muse-guardian/MuseAutoApprove" \
  /home/hatch/workspace/muse-guardian/MuseAutoApprove
do
  if [ -f "$c/muse-daemon.cjs" ]; then
    MUSE_APP="$c"
    break
  fi
done
if [ ! -f "$SETUP_DIR/.enable-muse-autoapprove" ]; then
  log "跳过 MuseAutoApprove（未放置 .enable-muse-autoapprove）"
elif [ -n "$MUSE_APP" ]; then
  export PATH="$BOX_HOME/.local/bin:$PATH"
  if ! command -v node >/dev/null 2>&1; then
    log "WARN: node 不可用，MuseAutoApprove 无法启动。装好 Node 后看门狗会再试。"
  else
    if ! (cd "$MUSE_APP" && node -e 'require("undici");require("ws");require("https-proxy-agent");require("sodium-native")' >/dev/null 2>&1); then
      if [ -f "$SETUP_DIR/muse-node_modules.tar.gz" ]; then
        log "解包离线依赖（muse-node_modules.tar.gz）。解出来的 node_modules 目录在电脑更新后不会被保存。"
        tar -xzf "$SETUP_DIR/muse-node_modules.tar.gz" -C "$MUSE_APP" >>"$LOG" 2>&1 \
          || log "WARN: 离线依赖解包失败"
      else
        log "尝试 npm install（无网时会失败）"
        (cd "$MUSE_APP" && npm install --no-audit --no-fund >>"$LOG" 2>&1) || log "WARN: npm install 失败"
      fi
    fi
    if [ ! -e "$MUSE_APP/data/muse-daemon.stop" ] && ! pgrep -f "[m]use-daemon.cjs" >/dev/null 2>&1; then
      mkdir -p "$MUSE_APP/log"
      (
        cd "$MUSE_APP" && GROK_BOT_RESTORE_ACTIVE=1 MUSE_PROXY="${https_proxy:-}" \
          setsid nohup node muse-daemon.cjs --loop 10000 --always --fallback-once >> log/muse-console.log 2>&1 &
      ) >/dev/null 2>&1 || true
      sleep 3
      pgrep -f "[m]use-daemon.cjs" >/dev/null 2>&1 && log "MuseAutoApprove 已启动" || log "WARN: MuseAutoApprove 启动失败"
    else
      log "MuseAutoApprove 已在运行或处于维护模式，跳过"
    fi
  fi
else
  log "启用了 MuseAutoApprove，但没有找到 muse-daemon.cjs"
fi

if [ -x /usr/bin/crontab ]; then
  (crontab -l 2>/dev/null | grep -v "watchdog.sh"; echo "* * * * * $SETUP_DIR/watchdog.sh") | crontab -
  log "cron 定时任务已写入"
  if ! cron_running; then
    if as_root service cron start >>"$LOG" 2>&1 || as_root /usr/sbin/cron >>"$LOG" 2>&1; then
      log "cron 守护进程已启动"
    else
      log "WARN: cron 守护进程启动失败"
    fi
  fi
else
  log "WARN: crontab 不可用，改用本机循环"
fi

if cron_running && cron_entry_present; then
  stop_watchdog_loop
  log "调度器：cron"
elif start_watchdog_loop; then
  log "调度器：watchdog-loop（没有可用的 cron）"
else
  log "WARN: cron 和 watchdog-loop 都没起来"
fi

if [ -f "$SETUP_DIR/.skip-sshd" ]; then
  log "跳过 sshd（.skip-sshd）"
elif [ -x /usr/sbin/sshd ]; then
  as_root mkdir -p /run/sshd
  as_root chown root:root /run/sshd
  as_root chmod 755 /run/sshd
  if [ ! -f /etc/ssh/ssh_host_rsa_key ]; then
    as_root ssh-keygen -A >>"$LOG" 2>&1 || log "WARN: ssh-keygen 失败"
  fi
  if ! pgrep -f "[/]usr/sbin/sshd" >/dev/null 2>&1; then
    as_root /usr/sbin/sshd >>"$LOG" 2>&1 && log "sshd 已启动" || log "WARN: sshd 启动失败"
  else
    log "sshd 已在运行"
  fi
else
  log "WARN: sshd 二进制缺失。若不需要 SSH，可 touch $SETUP_DIR/.skip-sshd"
fi

log "运行看门狗做最终校验"
bash "$SETUP_DIR/watchdog.sh" >>"$LOG" 2>&1 || true

log "===== 恢复结束 ====="
echo "OK: 恢复流程结束，详见 $LOG"
