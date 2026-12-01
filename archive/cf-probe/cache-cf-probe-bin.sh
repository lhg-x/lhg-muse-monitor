#!/usr/bin/env bash
# cache-cf-probe-bin.sh — 把 cf-probe 二进制缓存到本地，供重建后无网时离线安装。
#
# 为什么需要它：install-cf-probe.sh 只缓存了「安装脚本」，而安装脚本本身还要去
# GitHub releases 下载 8MB 左右的二进制。网络不可达时这一步会失败，探针就装不上。
# 把二进制也缓存一份到 setup 目录（放在 /workspace 下时，电脑更新后还在），恢复时零下载。
#
# 2026-12 在 Grok Bot 电脑上：/releases/latest/download/ 经过 release-assets
# 时会间歇返回 HTTP 618（约 430 字节）。直接用带版本号的地址更稳，失败再重试。
set -uo pipefail

SETUP_DIR="${CF_PROBE_SETUP_DIR:-$(cd "$(dirname "$0")" && pwd)}"
case "$(uname -m)" in
  x86_64|amd64)   ARCH=amd64 ;;
  aarch64|arm64)  ARCH=arm64 ;;
  armv7*|armv8l)  ARCH=armv7 ;;
  *) echo "[error] 不支持的架构 $(uname -m)" >&2; exit 1 ;;
esac

ASSET="cf-probe-linux-${ARCH}"
OUT="$SETUP_DIR/$ASSET"
TMP="$OUT.tmp.$$"
API="https://api.github.com/repos/huilang-me/cfsm-agent/releases/latest"
LATEST_URL="https://github.com/huilang-me/cfsm-agent/releases/latest/download/${ASSET}"

resolve_versioned_url() {
  local json tag
  json="$(curl -fsSL --connect-timeout 10 -m 30 "$API" 2>/dev/null)" || return 1
  tag="$(printf '%s' "$json" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("tag_name") or "")' 2>/dev/null)" || return 1
  [ -n "$tag" ] || return 1
  printf 'https://github.com/huilang-me/cfsm-agent/releases/download/%s/%s\n' "$tag" "$ASSET"
}

download_one() {
  local url="$1"
  echo "[info] 下载 $url"
  rm -f "$TMP"
  if curl -fL --connect-timeout 10 -m 300 -o "$TMP" "$url"; then
    return 0
  fi
  rm -f "$TMP"
  return 1
}

ok=0
if download_one "$LATEST_URL"; then
  ok=1
else
  echo "[warn] latest/download 失败，改用 GitHub API 解析到的版本地址" >&2
  versioned="$(resolve_versioned_url || true)"
  if [ -n "${versioned:-}" ]; then
    if download_one "$versioned"; then
      ok=1
    else
      echo "[warn] 版本地址第一次失败，3 秒后重试" >&2
      sleep 3
      download_one "$versioned" && ok=1
    fi
  fi
fi

if [ "$ok" != 1 ]; then
  if command -v gh >/dev/null 2>&1; then
    echo "[warn] curl 仍失败，尝试 gh release download" >&2
    tmpdir="$(mktemp -d)"
    if gh release download --repo huilang-me/cfsm-agent --pattern "$ASSET" --dir "$tmpdir" >/dev/null 2>&1 \
      && [ -f "$tmpdir/$ASSET" ]; then
      mv -f "$tmpdir/$ASSET" "$TMP"
      ok=1
    fi
    rm -rf "$tmpdir"
  fi
fi

if [ "$ok" != 1 ] || [ ! -s "$TMP" ]; then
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
