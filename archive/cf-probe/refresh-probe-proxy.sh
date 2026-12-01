#!/usr/bin/env bash
# refresh-probe-proxy.sh — 探针代理保鲜（幂等）。
# Muse 沙盒出网要走代理，而且密码会轮换。cf-probe 不认 HTTPS_PROXY，只认配置里的
# UPDATE_PROXY。Grok Bot 的托管电脑默认走自己的出口；只有当前环境真有 https_proxy
# 时才写入。值没变就不重启。
# 调用方：run-probe-install.sh（装完）、watchdog.sh（每分钟）。
# 不把代理 URL 写进日志。
set -uo pipefail
export GROK_BOT_RESTORE_ACTIVE=1

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/lib-paths.sh"
# shellcheck disable=SC1091
. "$HERE/lib-probe.sh"

proxy="${https_proxy:-}"
[ -n "$proxy" ] || exit 0
command -v awk >/dev/null 2>&1 || exit 0

changed=0
update_one() {
  local conf="$1" cur tmp
  [ -f "$conf" ] || return 0
  cur="$(grep '^UPDATE_PROXY=' "$conf" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '"' || true)"
  [ "$cur" = "$proxy" ] && return 0
  tmp="$(mktemp)"
  if grep -q '^UPDATE_PROXY=' "$conf" 2>/dev/null; then
    awk -v p="$proxy" '
      BEGIN { gsub(/\\/, "\\\\", p); gsub(/"/, "\\\"", p) }
      /^UPDATE_PROXY=/ { print "UPDATE_PROXY=\"" p "\""; next }
      { print }
    ' "$conf" >"$tmp" || { rm -f "$tmp"; return 1; }
  else
    cat "$conf" >"$tmp" || { rm -f "$tmp"; return 1; }
    awk -v p="$proxy" 'BEGIN { gsub(/\\/, "\\\\", p); gsub(/"/, "\\\"", p); print "UPDATE_PROXY=\"" p "\"" }' >>"$tmp"
  fi
  if [ -w "$conf" ]; then
    cat "$tmp" >"$conf" || { rm -f "$tmp"; return 1; }
    chmod 600 "$conf" 2>/dev/null || true
  else
    as_root tee "$conf" <"$tmp" >/dev/null || { rm -f "$tmp"; return 1; }
    as_root chmod 600 "$conf" >/dev/null 2>&1 || true
  fi
  rm -f "$tmp"
  changed=1
}

found=0
for conf in /etc/config/cf-probe/config.conf "${HOME:-}/.cf-probe/config.conf" "$BOX_HOME/.cf-probe/config.conf"; do
  [ -n "$conf" ] && [ -f "$conf" ] || continue
  found=1
  update_one "$conf" || echo "[probe-proxy] 配置写入失败"
done
[ "$found" = 1 ] || exit 0
if [ "$changed" = 1 ]; then
  restart_probe
  echo "[probe-proxy] UPDATE_PROXY 已更新并重启探针"
fi
exit 0
