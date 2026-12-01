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
done < <(find setup hooks init.sh.template -type f -name '*.sh' 2>/dev/null)

if ! cmp -s init.sh.template setup/box-init.sh; then
  bad "init.sh.template 与 setup/box-init.sh 不一致"
fi

if ! grep -q "<PROBE_ID>" setup/install-cf-probe.sh \
  || ! grep -q "<API_SECRET>" setup/install-cf-probe.sh \
  || ! grep -q "<WORKER_URL>" setup/install-cf-probe.sh; then
  bad "install-cf-probe.sh 里的占位符被换掉了"
fi

hatch_hits="$(grep -n -E '/home/hatch' setup/*.sh \
  | grep -v 'lib-paths.sh:' \
  | grep -v 'restore-all.sh:' \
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
[ -f "$tmp/dest/install-cf-probe.sh" ] || bad "没有复制 install-cf-probe.sh"
# 第二次安装保留已填写的探针脚本
sed -i 's/<PROBE_ID>/probe-test/' "$tmp/dest/install-cf-probe.sh"
GROK_BOT_SETUP_DIR="$tmp/dest" \
GROK_BOT_BASHRC="$tmp/bashrc" \
GROK_BOT_INSTALL_HOOK=0 \
  bash "$ROOT/setup/install-on-box.sh" >/dev/null
grep -q 'probe-test' "$tmp/dest/install-cf-probe.sh" || bad "重装覆盖了已填写的 install-cf-probe.sh"
# 把测试替身从临时文件清掉即可，仓库副本必须仍是占位符
grep -q '<PROBE_ID>' "$ROOT/setup/install-cf-probe.sh" || bad "仓库里的占位符被动过"

pkill -f "$tmp/setup/box-init.sh" 2>/dev/null || true
if [ "$fail" = 0 ]; then
  say "OK: self-check"
  exit 0
fi
exit 1
