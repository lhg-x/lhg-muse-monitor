#!/usr/bin/env bash
# run-probe-install.sh — 探针安装器的安全启动器。
# 背景：cf-probe 的 Go 安装器在安装时会按 cmdline 关键字清理旧进程，
# 直接跑 install-cf-probe.sh 会导致调用者自己的 shell 被误杀（cmdline 含关键字）。
# 对策：复制到无关键字临时路径 + setsid 独立会话运行，隔离两种误伤。
#
# 另一处坑：install-cf-probe.sh 内部用 `dirname "$0"` 定位 setup 目录。
# 脚本被复制到 /tmp 后 $0 是 /tmp 里的临时文件，dirname 会变成 /tmp ——
# 本地缓存路径（cf-probe-install.saved.sh）就指错了地方。
# 所以这里显式把真目录传下去：启动器 export CF_PROBE_SETUP_DIR，安装脚本优先读它。
set -uo pipefail

SETUP_DIR="${CF_PROBE_SETUP_DIR:-$(cd "$(dirname "$0")" && pwd)}"
SRC="$SETUP_DIR/install-cf-probe.sh"
LOG="$SETUP_DIR/logs/probe-install.log"
mkdir -p "$SETUP_DIR/logs"

TMP_RUN="$(mktemp /tmp/.sysinit-XXXXXXXX.sh)"
cp "$SRC" "$TMP_RUN"
chmod 600 "$TMP_RUN"

# 独立会话（新进程组），安装器即使杀进程组也伤不到调用者
export CF_PROBE_SETUP_DIR="$SETUP_DIR"
setsid bash "$TMP_RUN" >"$LOG" 2>&1 < /dev/null &
pid=$!
if wait "$pid"; then
  rc=0
else
  rc=$?
fi
rm -f "$TMP_RUN"
exit "$rc"
