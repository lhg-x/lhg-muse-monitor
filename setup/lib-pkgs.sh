#!/usr/bin/env bash
# lib-pkgs.sh — 离线 deb 安装公共函数（被 watchdog.sh / restore-all.sh source）。
# 策略：只安装缺失的包（避免降级镜像自带的新版本）；
# dpkg 跑两遍，第二遍解决 pre-depends 顺序问题（如 cron 依赖 cron-daemon-common 先 configure）。

# 锁是否被占用。fuser 在 psmisc 里，新镜像上经常没有，所以还看进程名和 flock。
dpkg_lock_held() {
  local f
  if command -v fuser >/dev/null 2>&1; then
    fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 && return 0
    fuser /var/lib/dpkg/lock >/dev/null 2>&1 && return 0
    fuser /var/lib/apt/lists/lock >/dev/null 2>&1 && return 0
  fi
  if pgrep -x apt-get >/dev/null 2>&1 || pgrep -x apt >/dev/null 2>&1 || pgrep -x dpkg >/dev/null 2>&1; then
    return 0
  fi
  # flock 打不开 root 拥有的锁文件时会返回非 0（如 66 Permission denied）。
  # 不能把“没权限检查”当成“锁被占用”，否则非 root 会空等满整段超时。
  if command -v flock >/dev/null 2>&1; then
    for f in /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock; do
      [ -e "$f" ] || continue
      if [ -w "$f" ] || [ "$(id -u)" -eq 0 ]; then
        if ! flock -n "$f" true 2>/dev/null; then
          return 0
        fi
      elif command -v sudo >/dev/null 2>&1 && sudo -n true >/dev/null 2>&1; then
        if ! sudo -n flock -n "$f" true 2>/dev/null; then
          return 0
        fi
      fi
    done
  fi
  return 1
}

# 等待 dpkg/apt 锁释放。电脑刚换过系统时，别的安装可能占着锁。
# 最多等 10 分钟，每 15 秒检查一次。没有 fuser 也不会把等待静默跳过。
wait_for_dpkg_lock() {
  local waited=0
  while dpkg_lock_held; do
    if [ "$waited" -ge 600 ]; then
      return 1
    fi
    sleep 15
    waited=$((waited + 15))
  done
  return 0
}

# install_offline_debs <deb-cache-dir> [log-file] [exclude-regex]
# exclude-regex 是包名的 grep -E。默认跳过 sshd 时用 ^openssh，避免把缓存里的 ssh 包装回去。
# 返回 0 表示成功（或无需安装），非 0 表示失败。
install_offline_debs() {
  local cache_dir="$1" log_file="${2:-/dev/null}" exclude_re="${3:-}"
  local missing="" deb pkg

  for deb in "$cache_dir"/*.deb; do
    [ -f "$deb" ] || continue
    pkg="$(dpkg-deb -f "$deb" Package 2>/dev/null)"
    if [ -n "$exclude_re" ] && printf '%s\n' "$pkg" | grep -Eq "$exclude_re"; then
      continue
    fi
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

  run_priv() {
    if [ "$(id -u)" -eq 0 ]; then
      "$@"
    elif type as_root >/dev/null 2>&1; then
      as_root "$@"
    else
      return 1
    fi
  }

  # shellcheck disable=SC2086
  if DEBIAN_FRONTEND=noninteractive run_priv dpkg --force-confdef --force-confold -i $missing >>"$log_file" 2>&1; then
    return 0
  fi
  # 第一遍可能因 pre-depends 顺序失败：configure 已解包的包，再装一遍
  run_priv dpkg --configure -a >>"$log_file" 2>&1 || true
  # shellcheck disable=SC2086
  if DEBIAN_FRONTEND=noninteractive run_priv dpkg --force-confdef --force-confold -i $missing >>"$log_file" 2>&1; then
    run_priv dpkg --configure -a >>"$log_file" 2>&1 || true
    return 0
  fi
  run_priv dpkg --configure -a >>"$log_file" 2>&1 || true
  return 1
}
