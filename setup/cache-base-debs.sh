#!/usr/bin/env bash
# cache-base-debs.sh — 在还能上网、也能 apt 的时候，把 cron 和 openssh-server
# 的 deb 依赖下载到 deb-cache。电脑更新会清掉已安装的包；缓存放在 /workspace 下，
# 下次恢复可以离线装回去。仓库不收录这些 deb。
set -uo pipefail
export GROK_BOT_RESTORE_ACTIVE=1

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/lib-paths.sh"
# shellcheck disable=SC1091
. "$HERE/lib-pkgs.sh"

CACHE="$SETUP_DIR/deb-cache"
mkdir -p "$CACHE"

if ! command -v apt-get >/dev/null 2>&1; then
  echo "[error] 没有 apt-get，无法下载离线包" >&2
  exit 1
fi

write_apt_proxy_conf
if ! as_root apt-get update; then
  echo "[error] apt-get update 失败" >&2
  exit 1
fi
# 包已经装上时，不加 --reinstall 就不会往 archives 里再下一份。
# 电脑更新后仍需要这些 deb，所以这里强制重下。
if ! as_root apt-get install -y --download-only --reinstall cron openssh-server; then
  echo "[error] 下载 cron/openssh-server 失败" >&2
  exit 1
fi

copied=0
for deb in /var/cache/apt/archives/*.deb; do
  [ -f "$deb" ] || continue
  cp -n "$deb" "$CACHE/" 2>/dev/null || cp -f "$deb" "$CACHE/"
  copied=$((copied + 1))
done
if [ "$copied" -eq 0 ]; then
  echo "[error] /var/cache/apt/archives 里没有 deb" >&2
  exit 1
fi
echo "OK: 已放入 $CACHE （$copied 个 deb）"
