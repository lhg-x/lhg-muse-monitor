#!/usr/bin/env bash
# lib-pkgs.sh — 离线 deb 安装公共函数（被 watchdog.sh / restore-all.sh source）。
# 策略：只安装缺失的包（避免降级镜像自带的新版本）；
# dpkg 跑两遍，第二遍解决 pre-depends 顺序问题（如 cron 依赖 cron-daemon-common 先 configure）。

# 等待 dpkg/apt 锁释放。重建刚完成时平台自己的包 reconciliation 可能占着锁，
# 直接 dpkg 会失败；最多等 10 分钟，每 15 秒检查一次（见 skill 避坑）。
wait_for_dpkg_lock() {
  local waited=0
  while fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 \
     || fuser /var/lib/dpkg/lock >/dev/null 2>&1; do
    if [ "$waited" -ge 600 ]; then
      return 1
    fi
    sleep 15
    waited=$((waited + 15))
  done
  return 0
}

# install_offline_debs <deb-cache-dir> [log-file]
# 返回 0 表示成功（或无需安装），非 0 表示失败。
install_offline_debs() {
  local cache_dir="$1" log_file="${2:-/dev/null}"
  local missing="" deb pkg

  for deb in "$cache_dir"/*.deb; do
    [ -f "$deb" ] || continue
    pkg="$(dpkg-deb -f "$deb" Package 2>/dev/null)"
    if [ -n "$pkg" ] && ! dpkg -l "$pkg" 2>/dev/null | grep -q "^ii"; then
      missing="$missing $deb"
    fi
  done

  if [ -z "$missing" ]; then
    return 0
  fi

  if ! wait_for_dpkg_lock; then
    echo "dpkg 锁等待超时" >>"$log_file"
    return 1
  fi

  # shellcheck disable=SC2086
  if DEBIAN_FRONTEND=noninteractive dpkg --force-confdef --force-confold -i $missing >>"$log_file" 2>&1; then
    return 0
  fi
  # 第一遍可能因 pre-depends 顺序失败：configure 已解包的包，再装一遍
  dpkg --configure -a >>"$log_file" 2>&1 || true
  # shellcheck disable=SC2086
  if DEBIAN_FRONTEND=noninteractive dpkg --force-confdef --force-confold -i $missing >>"$log_file" 2>&1; then
    dpkg --configure -a >>"$log_file" 2>&1 || true
    return 0
  fi
  dpkg --configure -a >>"$log_file" 2>&1 || true
  return 1
}
