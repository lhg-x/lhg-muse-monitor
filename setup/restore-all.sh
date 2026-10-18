#!/usr/bin/env bash
# restore-all.sh — 沙盒重建后一键恢复（幂等，可重复执行）：
#   基础包(cron/openssh, 优先离线缓存) → hermes → cf-probe → cron定时任务 → sshd → 看门狗
# 锁：脚本内部原子 mkdir（不用外层 flock，避免 fd 被拉起的守护进程继承导致后续恢复被跳过）。
set -uo pipefail

# HOME 加固：若当前 HOME 下找不到 setup 目录但 /home/hatch 下有，
# 说明运行环境异常（如 HOME=/root），纠正后再继续（见 skill 避坑）
if [ ! -d "$HOME/workspace/setup" ] && [ -d /home/hatch/workspace/setup ]; then
  export HOME=/home/hatch
fi

SETUP_DIR="$HOME/workspace/setup"
LOG="$SETUP_DIR/logs/restore.log"
LOCKDIR="$SETUP_DIR/.restore.lock"
MAX_RESTORE_SEC=1200  # 20 分钟：超时视为 stale 锁

# shellcheck disable=SC1091
. "$SETUP_DIR/lib-pkgs.sh"

export PATH="$HOME/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export DEBIAN_FRONTEND=noninteractive

mkdir -p "$SETUP_DIR/logs"
log() { echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

# --- 单实例锁（带超时的 stale 回收；恢复是限时操作，年龄规则可用） ---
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

log "===== 开始恢复 ====="

# --- 0. 等 apt/dpkg 锁（重建后平台可能在做包 reconciling，最多等 10 分钟） ---
for i in $(seq 1 20); do
  if ! fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 \
     && ! fuser /var/lib/apt/lists/lock >/dev/null 2>&1; then
    break
  fi
  log "apt/dpkg 锁被占用，等待 30s ($i/20)"
  sleep 30
done

# --- 1. 基础包：cron（定时任务）、openssh-server（sshd） ---
need_pkgs=0
[ -x /usr/bin/crontab ] || need_pkgs=1
[ -x /usr/sbin/sshd ]   || need_pkgs=1
if [ "$need_pkgs" = 1 ]; then
  log "安装基础包（优先离线缓存）"
  if install_offline_debs "$SETUP_DIR/deb-cache" "$LOG" \
     && [ -x /usr/bin/crontab ] && [ -x /usr/sbin/sshd ]; then
    log "离线缓存安装成功"
  else
    log "离线缓存不可用/不完整，回退 apt（可能较慢）"
    apt-get update -qq >>"$LOG" 2>&1
    apt-get install -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
      cron openssh-server >>"$LOG" 2>&1 || log "WARN: apt 安装基础包失败"
  fi
else
  log "基础包已存在，跳过"
fi

# --- 2. hermes（现有脚本，幂等：重装 + 恢复用户数据 + 重启网关） ---
# 用户选择跳过 Hermes（.skip-hermes 标记存在）时不装
if [ -f "$SETUP_DIR/.skip-hermes" ]; then
  log "跳过 hermes（用户选择不安装）"
else
  log "恢复 hermes"
  bash "$SETUP_DIR/restore-hermes.sh" >>"$LOG" 2>&1 && log "hermes 恢复完成" || log "WARN: hermes 恢复失败"
fi

# --- 3. cf-probe 探针（安装脚本幂等） ---
log "安装 cf-probe"
bash "$SETUP_DIR/run-probe-install.sh" >>"$LOG" 2>&1 && log "cf-probe 安装完成" || log "WARN: cf-probe 安装失败"

# --- 3b. MuseAutoApprove（重建后自动拉起）---
MUSE_APP="$HOME/workspace/muse-guardian/MuseAutoApprove"
if [ -f "$MUSE_APP/muse-daemon.cjs" ]; then
  export PATH="$HOME/.local/bin:$PATH"
  if ! command -v node >/dev/null 2>&1; then
    log "WARN: node 不可用，MuseAutoApprove 无法启动。装好 Node 后看门狗会自动拉起。"
  else
    if ! (cd "$MUSE_APP" && node -e 'require("undici");require("ws");require("https-proxy-agent");require("sodium-native")' >/dev/null 2>&1); then
      if [ -f "$HOME/workspace/setup/muse-node_modules.tar.gz" ]; then
        log "解包离线依赖（muse-node_modules.tar.gz）"
        tar -xzf "$HOME/workspace/setup/muse-node_modules.tar.gz" -C "$MUSE_APP" >>"$LOG" 2>&1 \
          || log "WARN: 离线依赖解包失败"
      else
        log "尝试 npm install（无网时会失败）"
        (cd "$MUSE_APP" && npm install --no-audit --no-fund >>"$LOG" 2>&1) || log "WARN: npm install 失败"
      fi
    fi
    if [ ! -e "$MUSE_APP/data/muse-daemon.stop" ] && ! pgrep -f "[m]use-daemon.cjs" >/dev/null 2>&1; then
      mkdir -p "$MUSE_APP/log"
      # MUSE_PROXY 从当前环境动态读（代理密码会轮换，不能写死）
      (cd "$MUSE_APP" && MUSE_PROXY="${https_proxy:-}" nohup node muse-daemon.cjs --loop 10000 --always --fallback-once >> log/muse-console.log 2>&1 &)
      sleep 3
      pgrep -f "[m]use-daemon.cjs" >/dev/null 2>&1 && log "MuseAutoApprove 已启动" || log "WARN: MuseAutoApprove 启动失败"
    else
      log "MuseAutoApprove 已在运行或处于维护模式，跳过"
    fi
  fi
else
  log "未安装 MuseAutoApprove，跳过"
fi

# --- 4. cron 定时任务：看门狗每 1 分钟（仓库推荐 1 分钟一轮询） ---
if [ -x /usr/bin/crontab ]; then
  (crontab -l 2>/dev/null | grep -v "watchdog.sh"; echo "* * * * * $SETUP_DIR/watchdog.sh") | crontab -
  log "cron 定时任务已写入"
  # 确保 cron 守护进程在跑
  if ! pgrep -f "[/]usr/sbin/cron" >/dev/null 2>&1; then
    (service cron start >>"$LOG" 2>&1 || /usr/sbin/cron >>"$LOG" 2>&1) && log "cron 守护进程已启动" || log "WARN: cron 守护进程启动失败"
  fi
else
  log "WARN: crontab 不可用，定时任务未写入"
fi

# --- 5. sshd ---
if [ -x /usr/sbin/sshd ]; then
  mkdir -p /run/sshd
  chown root:root /run/sshd; chmod 755 /run/sshd
  [ -f /etc/ssh/ssh_host_rsa_key ] || ssh-keygen -A >>"$LOG" 2>&1
  if ! pgrep -f "[/]usr/sbin/sshd" >/dev/null 2>&1; then
    /usr/sbin/sshd >>"$LOG" 2>&1 && log "sshd 已启动" || log "WARN: sshd 启动失败"
  else
    log "sshd 已在运行"
  fi
else
  log "WARN: sshd 二进制缺失"
fi

# --- 6. 立刻跑一次看门狗做最终校验 ---
log "运行看门狗做最终校验"
bash "$SETUP_DIR/watchdog.sh" >>"$LOG" 2>&1

log "===== 恢复结束 ====="
echo "OK: 恢复流程结束，详见 $LOG"
