#!/usr/bin/env bash
# restore-all.sh — 电脑被更新、Recover 或 Reset 之后的一键恢复（幂等）。
#   cron（优先离线缓存）→ hermes（.skip-hermes 时整段跳过）
#   → cron 或本机循环（不同时跑）→ sshd（.skip-sshd 时整段跳过）→ 看门狗
# 默认不安装、不拉起 cf-probe，也不处理 MuseAutoApprove。
# 锁用原子 mkdir。不要用 flock 包住整个脚本，避免描述符被子进程继承。
set -uo pipefail
export GROK_BOT_RESTORE_ACTIVE=1

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/lib-paths.sh"
# shellcheck disable=SC1091
. "$HERE/lib-sched.sh"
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
  deb_exclude=""
  apt_pkgs="cron"
  if [ -f "$SETUP_DIR/.skip-sshd" ]; then
    deb_exclude='^openssh'
  else
    apt_pkgs="cron openssh-server"
  fi
  install_offline_debs "$SETUP_DIR/deb-cache" "$LOG" "$deb_exclude" || true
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
    # shellcheck disable=SC2086
    if as_root apt-get update -qq >>"$LOG" 2>&1 \
      && as_root apt-get install -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
           $apt_pkgs >>"$LOG" 2>&1; then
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
