#!/usr/bin/env bash
# refresh-probe-proxy.sh — 探针代理保鲜（幂等）。
# 背景：沙盒出网必须走代理，且代理密码会轮换；探针不认环境变量代理，
# 只认配置里的 UPDATE_PROXY。把当前环境的代理写入探针配置，
# 只有值变化时才重写并重启服务（避免无意义重启）。
# 调用方：run-probe-install.sh（装完即注入）、watchdog.sh（每分钟对一次）。
set -uo pipefail

CONF="/etc/config/cf-probe/config.conf"
[ -f "$CONF" ] || exit 0
proxy="${https_proxy:-}"
[ -n "$proxy" ] || exit 0

cur="$(grep '^UPDATE_PROXY=' "$CONF" 2>/dev/null | cut -d= -f2- | tr -d '"' || true)"
if [ "$cur" != "$proxy" ]; then
  python3 - "$proxy" "$CONF" <<'PYEOF'
import sys
proxy, conf = sys.argv[1], sys.argv[2]
with open(conf) as f:
    lines = f.readlines()
out = [('UPDATE_PROXY="' + proxy + '"\n') if ln.startswith('UPDATE_PROXY=') else ln for ln in lines]
with open(conf, 'w') as f:
    f.writelines(out)
PYEOF
  chmod 600 "$CONF"
  if [ -f /etc/systemd/system/cf-probe.service ]; then
    systemctl restart cf-probe 2>/dev/null || true
  fi
  echo "[probe-proxy] UPDATE_PROXY 已更新并重启服务"
fi
exit 0
