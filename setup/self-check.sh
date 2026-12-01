#!/usr/bin/env bash
# self-check.sh — 不连外网、不改本机启动文件。检查语法、占位符，以及 shell hook 会立刻返回。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
fail=0
say() { printf '%s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*" >&2; fail=1; }

while IFS= read -r f; do
  if ! bash -n "$f"; then
    bad "bash -n $f"
  fi
done < <(find setup hooks archive -type f -name '*.sh' 2>/dev/null)

if ! grep -q "<PROBE_ID>" archive/cf-probe/install-cf-probe.sh \
  || ! grep -q "<API_SECRET>" archive/cf-probe/install-cf-probe.sh \
  || ! grep -q "<WORKER_URL>" archive/cf-probe/install-cf-probe.sh; then
  bad "归档的 install-cf-probe.sh 里的占位符被换掉了"
fi

default_hits="$(grep -n -E 'run-probe-install|ensure_probe|refresh-probe-proxy|install-cf-probe|muse-daemon|enable-muse-autoapprove' setup/*.sh \
  | grep -v 'self-check.sh:' \
  | grep -v -E ':[0-9]+:[[:space:]]*#' || true)"
if [ -n "$default_hits" ]; then
  printf '%s\n' "$default_hits" >&2
  bad "默认脚本仍会调用探针或 MuseAutoApprove"
fi

hatch_hits="$(grep -n -E '/home/hatch' setup/*.sh \
  | grep -v 'lib-paths.sh:' \
  | grep -v 'self-check.sh:' \
  | grep -v -E ':[0-9]+:[[:space:]]*#' || true)"
if [ -n "$hatch_hits" ]; then
  printf '%s\n' "$hatch_hits" >&2
  bad "setup 脚本里出现了意外的 /home/hatch（注释、lib-paths.sh 回退、restore-all.sh 旧目录探测除外）"
fi

HOOK="$ROOT/hooks/scripts/box-shell-hook.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/setup"
cat >"$tmp/setup/box-init.sh" <<EOF
#!/bin/bash
echo ran >>"$tmp/ran"
sleep 4
EOF
chmod +x "$tmp/setup/box-init.sh"

start=$(date +%s)
bash --noprofile --norc -c "set -euo pipefail; GROK_BOT_SETUP_DIR='$tmp/setup' source '$HOOK'; echo ALIVE" >"$tmp/out"
end=$(date +%s)
grep -q ALIVE "$tmp/out" || bad "set -e 下 source hook 没有回到调用方"
if [ $((end - start)) -ge 3 ]; then
  bad "source hook 花了 $((end - start)) 秒，调用方被堵住了"
fi
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [ -f "$tmp/ran" ] && break
  sleep 0.2
done
[ -f "$tmp/ran" ] || bad "hook 没有启动 box-init"
before=$(wc -l <"$tmp/ran" | tr -d ' ')
bash --noprofile --norc -c "GROK_BOT_SETUP_DIR='$tmp/setup' source '$HOOK'"
sleep 0.4
after=$(wc -l <"$tmp/ran" | tr -d ' ')
[ "$before" = "$after" ] || bad "15 分钟内第二次 source 又启动了一次"

mkdir -p "$tmp/setup2"
touch "$tmp/setup2/DISABLE_SHELL_HOOK"
cat >"$tmp/setup2/box-init.sh" <<EOF
#!/bin/bash
echo ran >>"$tmp/ran-disabled"
EOF
chmod +x "$tmp/setup2/box-init.sh"
bash --noprofile --norc -c "GROK_BOT_SETUP_DIR='$tmp/setup2' source '$HOOK'"
sleep 0.3
[ ! -f "$tmp/ran-disabled" ] || bad "DISABLE_SHELL_HOOK 之后仍然启动了 box-init"

# 新的 boot id 应立刻再跑一次
echo "not-this-boot 1" >"$tmp/setup/state/shell-hook-stamp"
before=$(wc -l <"$tmp/ran" | tr -d ' ')
bash --noprofile --norc -c "GROK_BOT_SETUP_DIR='$tmp/setup' source '$HOOK'"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  after=$(wc -l <"$tmp/ran" | tr -d ' ')
  [ "$after" -gt "$before" ] && break
  sleep 0.2
done
[ "$after" -gt "$before" ] || bad "boot id 变化后没有重新启动"

# 路径解析：脚本自己的目录优先，除非设置了 GROK_BOT_SETUP_DIR
paths=$(bash --noprofile --norc -c "source '$ROOT/setup/lib-paths.sh'; printf '%s\n' \"\$SETUP_DIR\"")
[ "$paths" = "$ROOT/setup" ] || bad "默认 SETUP_DIR 不是仓库里的 setup（得到 $paths）"
paths=$(GROK_BOT_SETUP_DIR="$tmp/setup" bash --noprofile --norc -c "source '$ROOT/setup/lib-paths.sh'; printf '%s\n' \"\$SETUP_DIR\"")
[ "$paths" = "$tmp/setup" ] || bad "GROK_BOT_SETUP_DIR 没有覆盖 SETUP_DIR"

# 安装器只写临时目录，不碰真实家目录，也不写 /workspace/setup
GROK_BOT_SETUP_DIR="$tmp/dest" \
GROK_BOT_BASHRC="$tmp/bashrc" \
  bash "$ROOT/setup/install-on-box.sh" >"$tmp/install-out"
grep -q 'grok-bot-monitor' "$tmp/bashrc" || bad "安装器没有写入 bashrc 标记"
grep -q "$tmp/dest/box-shell-hook.sh" "$tmp/bashrc" || bad "bashrc 没有指向安装目录里的 hook"
[ -f "$tmp/dest/.skip-hermes" ] || bad "首次安装没有创建 .skip-hermes"
[ -f "$tmp/dest/.skip-sshd" ] || bad "首次安装没有创建 .skip-sshd"
[ ! -e "$tmp/dest/install-cf-probe.sh" ] || bad "默认安装复制了探针脚本"
# 操作者删掉 .skip-sshd 之后，再次安装不要写回去
rm -f "$tmp/dest/.skip-sshd"
GROK_BOT_SETUP_DIR="$tmp/dest" \
GROK_BOT_INSTALL_HOOK=0 \
  bash "$ROOT/setup/install-on-box.sh" >/dev/null
[ ! -e "$tmp/dest/.skip-sshd" ] || bad "再次安装把操作者删掉的 .skip-sshd 写了回去"
# 覆盖已有且内容不同的文件前要备份
printf 'old-health\n' >"$tmp/dest/health-check.sh"
GROK_BOT_SETUP_DIR="$tmp/dest" \
GROK_BOT_INSTALL_HOOK=0 \
  bash "$ROOT/setup/install-on-box.sh" >"$tmp/install-backup-out"
grep -q '已备份将覆盖的' "$tmp/install-backup-out" || bad "覆盖不同文件时没有备份提示"
bak="$(find "$tmp/dest/state" -name 'health-check.sh.bak.*' | head -1)"
[ -n "$bak" ] || bad "没有 health-check.sh 的备份"
grep -q 'old-health' "$bak" || bad "备份不是被覆盖前的内容"
grep -q 'old-health' "$tmp/dest/health-check.sh" && bad "旧 health-check.sh 没有被仓库版本替换"

# 带上两个跳过文件时，健康检查不应提探针、sshd 或 Hermes
mkdir -p "$tmp/hc"
touch "$tmp/hc/.skip-hermes" "$tmp/hc/.skip-sshd"
hc_out="$(GROK_BOT_SETUP_DIR="$tmp/hc" bash "$ROOT/setup/health-check.sh" || true)"
printf '%s\n' "$hc_out" | grep -q 'cf-probe' && bad "健康检查仍提到 cf-probe"
printf '%s\n' "$hc_out" | grep -q 'sshd' && bad "跳过 sshd 后健康检查仍提到 sshd"
printf '%s\n' "$hc_out" | grep -q 'hermes' && bad "跳过 Hermes 后健康检查仍提到 hermes"

# 打不开的 dpkg 锁不能当成占用。函数写死了系统路径，这里只在当前用户
# 打不开这些文件时检查：应很快返回，且在没有 apt/dpkg 进程时不是“占用”。
if ! pgrep -x apt-get >/dev/null 2>&1 && ! pgrep -x apt >/dev/null 2>&1 && ! pgrep -x dpkg >/dev/null 2>&1; then
  # shellcheck disable=SC1091
  . "$ROOT/setup/lib-pkgs.sh"
  if [ -e /var/lib/dpkg/lock ] && [ ! -w /var/lib/dpkg/lock ] && [ "$(id -u)" -ne 0 ]; then
    if ! sudo -n true >/dev/null 2>&1; then
      dpkg_lock_held && bad "没有权限打开 dpkg 锁时被当成占用"
    fi
  fi
fi

pkill -f "$tmp/setup/box-init.sh" 2>/dev/null || true
if [ "$fail" = 0 ]; then
  say "OK: self-check"
  exit 0
fi
exit 1
