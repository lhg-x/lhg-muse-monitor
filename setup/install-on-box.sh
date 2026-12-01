#!/usr/bin/env bash
# install-on-box.sh — 把仓库里的脚本装到 Grok Bot 电脑的 /workspace/setup。
# 从仓库副本运行，例如：
#   git clone <repo> /workspace/src/lhg-muse-monitor
#   bash /workspace/src/lhg-muse-monitor/setup/install-on-box.sh
# 入口只用 setup/box-init.sh。默认写上 .skip-hermes 和 .skip-sshd。
# 不安装 cf-probe，也不注册旧的 Muse/hatch hook。
set -euo pipefail

SOURCE_SETUP="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SOURCE_SETUP/.." && pwd)"
if [ ! -f "$SOURCE_SETUP/box-init.sh" ]; then
  echo "找不到 box-init 入口。请从仓库副本运行。" >&2
  exit 1
fi

DEST="${GROK_BOT_SETUP_DIR:-/workspace/setup}"
if [ "$SOURCE_SETUP" = "$DEST" ]; then
  echo "警告：安装目录就是仓库里的 setup/。运行产生的日志和跳过标记不要提交。" >&2
fi
mkdir -p "$DEST/state" "$DEST/logs"

copy_scripts() {
  local f base
  [ "$SOURCE_SETUP" = "$DEST" ] && return 0
  for f in "$SOURCE_SETUP"/*; do
    [ -f "$f" ] || continue
    base="$(basename "$f")"
    case "$base" in
      *.log) continue ;;
    esac
    # 这台电脑上可能已有另一套保活脚本（例如 health-check.sh）。
    # 内容不同就先备份，避免直接覆盖正在用的文件。
    if [ -f "$DEST/$base" ] && ! cmp -s "$f" "$DEST/$base"; then
      mkdir -p "$DEST/state"
      cp -a "$DEST/$base" "$DEST/state/${base}.bak.$(date +%Y%m%d%H%M%S)"
      echo "已备份将覆盖的 $DEST/$base"
    fi
    cp -a "$f" "$DEST/$base"
  done
}

copy_scripts

if [ -f "$REPO_ROOT/hooks/scripts/box-shell-hook.sh" ]; then
  if [ -f "$DEST/box-shell-hook.sh" ] && ! cmp -s "$REPO_ROOT/hooks/scripts/box-shell-hook.sh" "$DEST/box-shell-hook.sh"; then
    mkdir -p "$DEST/state"
    cp -a "$DEST/box-shell-hook.sh" "$DEST/state/box-shell-hook.sh.bak.$(date +%Y%m%d%H%M%S)"
    echo "已备份将覆盖的 $DEST/box-shell-hook.sh"
  fi
  cp -a "$REPO_ROOT/hooks/scripts/box-shell-hook.sh" "$DEST/box-shell-hook.sh"
fi

chmod 755 "$DEST"/*.sh 2>/dev/null || true
chmod 644 "$DEST"/lib-*.sh "$DEST/box-shell-hook.sh" 2>/dev/null || true
chmod 755 "$DEST/box-init.sh" "$DEST/watchdog.sh" "$DEST/watchdog-loop.sh" \
  "$DEST/restore-all.sh" "$DEST/health-check.sh" "$DEST/install-on-box.sh" 2>/dev/null || true

if [ ! -f "$DEST/state/install-initialized" ]; then
  touch "$DEST/.skip-hermes"
  date -Is >"$DEST/state/install-initialized"
  echo "已创建 $DEST/.skip-hermes。要装 Hermes 就删掉这个文件。"
fi
# 新默认是不装 sshd。已经删掉跳过文件的机器，靠这个标记避免下次安装又写回去。
if [ ! -f "$DEST/state/sshd-default-applied" ]; then
  touch "$DEST/.skip-sshd"
  date -Is >"$DEST/state/sshd-default-applied"
  echo "已创建 $DEST/.skip-sshd。要装 sshd 就删掉这个文件后再跑恢复。"
fi

if [ "${GROK_BOT_INSTALL_HOOK:-1}" = "1" ]; then
  BEGIN="# >>> grok-bot-monitor >>>"
  END="# <<< grok-bot-monitor <<<"
  install_marker() {
    local file="$1" tmp first
    mkdir -p "$(dirname "$file")"
    if [ -f "$file" ]; then
      cp -a "$file" "$DEST/state/$(basename "$file").bak.$(date +%Y%m%d%H%M%S)"
    else
      : >"$file"
    fi
    tmp="$(mktemp)"
    if [ -s "$file" ] && grep -qF "$BEGIN" "$file" && grep -qF "$END" "$file"; then
      awk -v b="$BEGIN" -v e="$END" -v cmt="$CMT" -v cmd="$CMD" '
        $0 == b { print b; print cmt; print cmd; print e; skip=1; next }
        skip && $0 == e { skip=0; next }
        skip { next }
        { print }
      ' "$file" >"$tmp"
    elif [ ! -s "$file" ]; then
      printf '%s\n%s\n%s\n%s\n' "$BEGIN" "$CMT" "$CMD" "$END" >"$tmp"
    else
      {
        IFS= read -r first || true
        if [ "${first#\#!}" != "$first" ]; then
          printf '%s\n' "$first"
          printf '%s\n%s\n%s\n%s\n' "$BEGIN" "$CMT" "$CMD" "$END"
          cat
        else
          printf '%s\n%s\n%s\n%s\n' "$BEGIN" "$CMT" "$CMD" "$END"
          printf '%s\n' "$first"
          cat
        fi
      } <"$file" >"$tmp"
    fi
    mv "$tmp" "$file"
  }

  CMT="# 保活入口。删除本段到结束标记即可卸下。不要在启动文件里直接后台挂长任务。"
  CMD="[ -r ${DEST}/box-shell-hook.sh ] && . ${DEST}/box-shell-hook.sh"

  if [ -n "${GROK_BOT_BASHRC:-}" ]; then
    install_marker "$GROK_BOT_BASHRC"
  else
    if [ -d /home/box ]; then
      BOX_HOME=/home/box
    elif [ -n "${HOME:-}" ] && [ "$HOME" != /root ]; then
      BOX_HOME="$HOME"
    else
      echo "找不到家目录，没有写入 shell hook。可设置 GROK_BOT_BASHRC 后重跑。" >&2
      BOX_HOME=""
    fi
    if [ -n "${BOX_HOME:-}" ]; then
      install_marker "$BOX_HOME/.bashrc"
      if [ -f "$BOX_HOME/.profile" ]; then
        install_marker "$BOX_HOME/.profile"
      fi
      echo "已写入 shell hook：$BOX_HOME/.bashrc"
    fi
  fi
else
  echo "GROK_BOT_INSTALL_HOOK=0，跳过 shell hook"
fi

cat <<EOF

装好了：$DEST
默认不装 cf-probe、sshd、Hermes，也不跑 MuseAutoApprove。
接下来：
  1. bash $DEST/box-init.sh --caller manual
     看到 health_exit=0 再往下。
  2. 按 docs/部署手册.md 让一个 Bot 建每 2 小时的 routine。shell hook 保持开着。
  3. 可选：bash $DEST/cache-base-debs.sh 只缓存 cron，供离线重装。
     Enterprise 才需要 Team Setup Script，manifest 里不要写密钥。
EOF
