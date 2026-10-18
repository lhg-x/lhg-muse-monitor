#!/usr/bin/env bash
# health-check.sh — 沙盒健康检查，供平台 hook 探针（keepalive-tripwire）与看门狗调用。
# 退出码：0=健康；1=需要恢复（疑似重建或关键服务全挂）。实现只返回 0/1；
#          调用方（hook 探针）：rc=1 立即唤醒恢复；非 0/1 累计连续 3 次才唤醒。
#
# 检查项（与 watchdog.sh / restore-all.sh 保持一致）：
#   1. cf-probe systemd 服务 active
#   2. hermes 微信网关进程存活
#   3. sshd 进程存活
#   4. cron 进程存活 且 crontab 里有看门狗

# HOME 加固：若当前 HOME 下找不到 setup 目录但 /home/hatch 下有，
# 说明运行环境异常（如 HOME=/root），纠正后再继续（见 skill 避坑）
if [ ! -d "$HOME/workspace/setup" ] && [ -d /home/hatch/workspace/setup ]; then
  export HOME=/home/hatch
fi

SETUP_DIR="$HOME/workspace/setup"
failures=""

if [ "$(systemctl is-active cf-probe 2>/dev/null)" != "active" ]; then
  failures="$failures cf-probe"
fi
# hermes 微信网关：只有配置过微信账号（有账号凭据）才检查进程；
# 从未配置（用户选择不装 Hermes）则跳过，与 watchdog.sh 的逻辑一致
if compgen -G "$HOME/.hermes/weixin/accounts/*.json" > /dev/null 2>&1; then
  if ! pgrep -f "hermes-agent.*[g]ateway" >/dev/null 2>&1; then
    failures="$failures hermes-gateway"
  fi
fi
if ! pgrep -f "[/]usr/sbin/sshd" >/dev/null 2>&1; then
  failures="$failures sshd"
fi
if ! pgrep -f "[/]usr/sbin/cron" >/dev/null 2>&1; then
  failures="$failures cron-daemon"
fi
if ! crontab -l 2>/dev/null | grep -q "watchdog.sh"; then
  failures="$failures cron-entry"
fi

if [ -z "$failures" ]; then
  echo "OK: all services healthy"
  exit 0
fi

# 区分"重建"还是"普通故障"：/usr 关键二进制都没了 => 重建
if [ ! -x /usr/bin/crontab ] || [ ! -x /usr/sbin/sshd ] || [ ! -f /usr/local/bin/cf-probe ]; then
  echo "REBUILD_DETECTED: missing base binaries; failed:$failures"
  exit 1
fi

echo "DEGRADED: failed:$failures"
exit 1
