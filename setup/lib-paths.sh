#!/usr/bin/env bash
# lib-paths.sh — 解析 Grok Bot 电脑上的持久化路径。被各脚本 source，不要直接执行。
#
# 依据（改路径前先重读，不要按名字全局替换）：
# - 官方文档把持久化项目文件放在 /workspace：
#   https://docs.grok.com/grok-bot/computer-and-apps
#   电脑更新 / Recover / Reset 会丢掉已安装的软件包；node_modules 和 Python
#   虚拟环境不会被保存。文件、浏览器状态和已支持的登录会从保存的副本回来。
# - 工作人员在论坛里写过这台电脑的家目录是 /home/box（用户 box）。
#   另有在真机上核对过的社区记录：系统用户是 box，可用免密 sudo -n。
# - Muse 时代（2026-10）的家目录是 /home/hatch，脚本在 ~/workspace/setup。
#   那棵目录只作为旧机器的回退，不是 Grok Bot 的安装位置。

resolve_box_paths() {
  local lib_dir
  lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

  if [ -n "${GROK_BOT_SETUP_DIR:-}" ]; then
    SETUP_DIR="$GROK_BOT_SETUP_DIR"
  elif [ -f "$lib_dir/restore-all.sh" ]; then
    SETUP_DIR="$lib_dir"
  elif [ -d /workspace/setup ]; then
    SETUP_DIR=/workspace/setup
  elif [ -n "${HOME:-}" ] && [ -d "$HOME/workspace/setup" ]; then
    SETUP_DIR="$HOME/workspace/setup"
  elif [ -d /home/box/workspace/setup ]; then
    SETUP_DIR=/home/box/workspace/setup
  elif [ -d /home/hatch/workspace/setup ]; then
    SETUP_DIR=/home/hatch/workspace/setup
  else
    SETUP_DIR=/workspace/setup
  fi

  if [ -d /home/box ]; then
    BOX_HOME=/home/box
  elif [ -n "${HOME:-}" ] && [ "$HOME" != /root ]; then
    BOX_HOME="$HOME"
  elif [ -d /home/hatch ]; then
    BOX_HOME=/home/hatch
  else
    BOX_HOME="${HOME:-/home/box}"
  fi

  # cron 和开机脚本有时以 HOME=/root 启动。家目录存在时，把 HOME 指回去，
  # 避免把状态写进 root 的家目录。
  if [ "${HOME:-/root}" = /root ] && [ -d "$BOX_HOME" ]; then
    export HOME="$BOX_HOME"
  fi

  if [ -d /workspace ]; then
    BACKUP_ROOT=/workspace/backups
  else
    BACKUP_ROOT="$BOX_HOME/workspace/backups"
  fi
}

resolve_box_paths

# 当前用户是 root 就直接跑；否则只用免密 sudo。没有 sudo 时返回非 0，调用方记日志并跳过。
as_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1 && sudo -n true >/dev/null 2>&1; then
    # sudo 默认会清掉环境变量，debian 安装需要 DEBIAN_FRONTEND。
    sudo -n env DEBIAN_FRONTEND="${DEBIAN_FRONTEND:-noninteractive}" "$@"
  else
    return 1
  fi
}

# 把当前环境里的代理写进 apt 配置。没有 https_proxy 就什么都不做。
# 不把代理 URL 打进日志。Muse 沙盒必须走代理；Grok Bot 的托管电脑默认有自己的出口，
# 只有环境里真的设置了 https_proxy 才写这个文件。
write_apt_proxy_conf() {
  [ -n "${https_proxy:-}" ] || return 0
  local body dest
  dest=/etc/apt/apt.conf.d/99-sandbox-proxy
  body="$(printf 'Acquire::http::Proxy "%s";\nAcquire::https::Proxy "%s";\n' \
    "${http_proxy:-$https_proxy}" "$https_proxy")"
  if [ "$(id -u)" -eq 0 ]; then
    printf '%s' "$body" >"$dest" 2>/dev/null || true
  elif command -v sudo >/dev/null 2>&1 && sudo -n true >/dev/null 2>&1; then
    printf '%s' "$body" | sudo -n tee "$dest" >/dev/null 2>&1 || true
  fi
}
