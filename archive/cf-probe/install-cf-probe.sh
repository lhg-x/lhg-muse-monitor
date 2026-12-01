#!/usr/bin/env bash
# install-cf-probe.sh — 安装/重装 cf-probe 探针（幂等，可反复执行）。
#
# 仓库里这三个值必须一直是占位符。部署时只改电脑上的副本
# /workspace/setup/install-cf-probe.sh（chmod 600），改完确认 grep 不到尖括号占位符。
# 不要把真实探针 ID、API_SECRET 或 Worker URL 提交回仓库，也不要贴进聊天。
#
# 结构对照上游（huilang-me/cfsm-agent install.sh）：
# 1. 优先下载最新安装器，失败时用本地缓存 cf-probe-install.saved.sh，
# 下载成功顺手更新缓存——重建时网络不可靠，本地兜底是必须的。
# 2. 安装命令走 `install -id=… -secret=… -url=<worker>/update …`（参数名与上游一致）。
# 3. 额外加固：
# a. SETUP_DIR 支持 CF_PROBE_SETUP_DIR 覆盖 —— 因为探针安装必须经
# run-probe-install.sh 启动器，而启动器会把脚本复制到 /tmp 运行，
# 此时 dirname "$0" 会变成 /tmp，本地缓存就找错地方了。
# b. 安装器与本地二进制缓存双兜底：无网时可直接跑缓存的 cf-probe 二进制
# （releases/latest/download/cf-probe-linux-amd64，与安装器下载的同一个文件；
# 该二进制支持 `install` 子命令）。
set -euo pipefail

SETUP_DIR="${CF_PROBE_SETUP_DIR:-$(cd "$(dirname "$0")" && pwd)}"
SAVED="$SETUP_DIR/cf-probe-install.saved.sh"
LATEST="$SETUP_DIR/cf-probe-install.latest.sh"
INSTALL_SRC='https://raw.githubusercontent.com/huilang-me/cfsm-agent/main/install.sh'

# ===== 部署时替换这三行 =====
PROBE_ID='<PROBE_ID>'
API_SECRET='<API_SECRET>'
WORKER_URL='<WORKER_URL>'
# ==========================

# 可选：自定义网络质量测试节点（留空=用 agent 内置节点）。
# CF 后台「添加服务器」生成的安装命令里会带这组参数，原样抄过来即可。
CT_NODE='gd-ct-dualstack.ip.zstaticcdn.com'
CU_NODE='gd-cu-dualstack.ip.zstaticcdn.com'
CM_NODE='gd-cm-dualstack.ip.zstaticcdn.com'

# 本地二进制缓存（由 cache-cf-probe-bin.sh 生成；按当前架构命名）
case "$(uname -m)" in
x86_64|amd64) BIN_ARCH=amd64;;
aarch64|arm64) BIN_ARCH=arm64;;
armv7*|armv8l) BIN_ARCH=armv7;;
*) BIN_ARCH=unsupported;;
esac
BIN_CACHE="$SETUP_DIR/cf-probe-linux-${BIN_ARCH}"

ARGS=(install "-id=${PROBE_ID}" "-secret=${API_SECRET}" "-url=${WORKER_URL}/update"
-collect_interval=0 -interval=60 -connection_mode=http -ping_mode=tcp
-reset_day=1 -auto_update=0)
[ -n "$CT_NODE" ] && ARGS+=("-ct=${CT_NODE}")
[ -n "$CU_NODE" ] && ARGS+=("-cu=${CU_NODE}")
[ -n "$CM_NODE" ] && ARGS+=("-cm=${CM_NODE}")

# 占位符自检：没换干净就别装，免得装出个连不上后台的探针
for v in "$PROBE_ID" "$API_SECRET" "$WORKER_URL"; do
case "$v" in
*'<'*'>'*)
echo "[error] 占位符未替换：$v" >&2
exit 1;;
esac
done

installer=""
if curl -fsSL "$INSTALL_SRC" -o "$LATEST" 2>/dev/null && [ -s "$LATEST" ]; then
chmod 600 "$LATEST"
cp -f "$LATEST" "$SAVED"
chmod 600 "$SAVED"
installer="$LATEST"
echo "[info] 已下载上游安装器，并更新本地缓存 $SAVED"
elif [ -f "$SAVED" ]; then
installer="$SAVED"
echo "[warn] 上游下载失败，使用本地缓存安装器 $SAVED" >&2
else
echo "[warn] 上游下载失败且本地无缓存安装器，尝试二进制缓存" >&2
fi

if [ -n "$installer" ]; then
if sh "$installer" "${ARGS[@]}"; then
echo "OK: cf-probe 安装完成（安装器路径）"
exit 0
fi
echo "[warn] 安装器执行失败，回退到本地二进制缓存" >&2
fi

if [ -x "$BIN_CACHE" ]; then
if "$BIN_CACHE" "${ARGS[@]}"; then
echo "OK: cf-probe 安装完成（本地二进制缓存 $BIN_CACHE）"
exit 0
fi
echo "[error] 本地二进制缓存安装失败" >&2
exit 1
fi

echo "[error] 无法安装 cf-probe：网络不可达，且没有安装器/二进制缓存。" >&2
echo "[error] 处理：联网后重跑本脚本，或先跑 cache-cf-probe-bin.sh 缓存二进制（该缓存每次部署都建议做一份）。" >&2
exit 1
