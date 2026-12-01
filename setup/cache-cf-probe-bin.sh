#!/usr/bin/env bash
# cache-cf-probe-bin.sh — 把 cf-probe 二进制缓存到本地，供重建后无网时离线安装。
#
# 为什么需要它：install-cf-probe.sh 只缓存了「安装脚本」，而安装脚本本身还要去
# GitHub releases 下载 8MB 左右的二进制。网络不可达时这一步会失败，探针就装不上。
# 把二进制也缓存一份到 setup 目录（放在 /workspace 下时，电脑更新后还在），恢复时零下载。
set -uo pipefail

SETUP_DIR="${CF_PROBE_SETUP_DIR:-$(cd "$(dirname "$0")" && pwd)}"
case "$(uname -m)" in
  x86_64|amd64)   ARCH=amd64 ;;
  aarch64|arm64)  ARCH=arm64 ;;
  armv7*|armv8l)  ARCH=armv7 ;;
  *) echo "[error] 不支持的架构 $(uname -m)" >&2; exit 1 ;;
esac

URL="https://github.com/huilang-me/cfsm-agent/releases/latest/download/cf-probe-linux-${ARCH}"
OUT="$SETUP_DIR/cf-probe-linux-${ARCH}"
TMP="$OUT.tmp.$$"

echo "[info] 下载 $URL"
if ! curl -fL --connect-timeout 10 -m 300 -o "$TMP" "$URL"; then
  rm -f "$TMP"
  echo "[error] 下载失败，二进制缓存未更新" >&2
  exit 1
fi
chmod 755 "$TMP"

# 自检：能识别 install 子命令才算是个能用的探针二进制
if ! timeout 10 "$TMP" --help 2>&1 | grep -q 'cf-probe install'; then
  rm -f "$TMP"
  echo "[error] 下载的文件不像 cf-probe 二进制（自检失败），已丢弃" >&2
  exit 1
fi

mv -f "$TMP" "$OUT"
sha256sum "$OUT" | awk '{print $1}' > "$OUT.sha256"
echo "OK: 已缓存 $OUT ($(stat -c %s "$OUT") 字节)"
echo "    sha256=$(cat "$OUT.sha256")"
