#!/usr/bin/env bash
# backup-hermes.sh — 把 ~/.hermes 里不可再生的用户数据备份到 /workspace/backups。
#
# 备份内容：config.yaml、.env（含 API Key）、memories/、skills/、sessions/、hooks/ 等
# 排除内容：hermes-agent/（git 仓库可重下）、tools/（可重装）、cache/、installs/、logs/
#
# 安全规则（2026-09-26 复核后收紧为 fail closed）：
#  ~/.hermes 里有三个 WAL 模式的活跃数据库（state.db / kanban.db / shared-state.db）。
#  网关运行时用 rsync/cp 直接复制 db+WAL+SHM 会得到跨时刻的撕裂快照——
#  压测实测单轮最多静默丢 38000 行，而且 `PRAGMA integrity_check` 对撕裂备份
#  照样返回 ok，也就是说"拷完跑个 integrity_check"根本验证不出这个 bug。
#  所以：三个库一律 `sqlite3 .backup` 在线热备；
#  **任何一步失败就地停手（exit 1），绝不回退到裸 cp**——
#  回退裸 cp 会把一份可能撕裂的库盖到上一份好备份上，等于用坏备份换掉好备份。
#  失败时保留上一份好备份，并打印明确错误让人来处理。
#
# 实现要点（都是实测踩出来的）：
#  - 热备产物写到 DST 之外的 stage 目录。不能放在 DST 里：rsync --delete 会把
#    源目录里不存在的文件删掉，临时文件正好会被它顺手清理掉（实测 mv 时文件已消失）。
#  - 全部成功后才把三个库 mv 进 DST（同文件系统 rename，原子）；失败整次作废，
#    三个库都保持上一份好备份。
#  - .last-success 只在整次成功时写，并被 rsync 排除，用来回答"到底哪次成功过"。
# 退出码：0=全部成功；1=至少一个库失败（旧备份保持不变）。
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/lib-paths.sh"
SRC="$BOX_HOME/.hermes"
DST="$BACKUP_ROOT/hermes-home"
STAGE="$BACKUP_ROOT/.hermes-db-stage"
SQLITE_DBS="state.db kanban.db shared-state.db"

failed=0
err() { echo "[error] $*" >&2; failed=1; }

mkdir -p "$DST"
rm -rf "$STAGE"
mkdir -p "$STAGE"

# --- 0. 前置检查：有活库就必须有 sqlite3；没有就 fail closed，不做任何降级复制 ---
need_sqlite=0
for db in $SQLITE_DBS; do
  [ -f "$SRC/$db" ] && need_sqlite=1
done
if [ "$need_sqlite" = 1 ] && ! command -v sqlite3 >/dev/null 2>&1; then
  err "本机没有 sqlite3，无法为 3 个 WAL 活库做一致备份。请先装（apt-get install -y sqlite3）后重跑；本次未改动备份目录。"
  exit 1
fi

# --- 1. 数据库：在线热备到 stage（完全不碰 DST 里的旧备份） ---
declare -A TMP_DB=()
for db in $SQLITE_DBS; do
  [ -f "$SRC/$db" ] || { echo "[info] $SRC/$db 不存在，跳过"; continue; }
  tmp="$STAGE/$db"
  rm -f "$tmp"
  if ! sqlite3 "$SRC/$db" ".backup '$tmp'" 2>/dev/null; then
    rm -f "$tmp"
    err "$db 在线热备失败（sqlite3 .backup 返回非 0）。旧备份已保留，未做任何覆盖。"
    continue
  fi
  # 备份产物自身的可读性检查（注意：这发现不了"撕裂"，撕裂是靠 .backup 本身避免的）
  if ! sqlite3 "$tmp" "PRAGMA quick_check;" 2>/dev/null | grep -q '^ok$'; then
    rm -f "$tmp"
    err "$db 热备产物 quick_check 未返回 ok。旧备份已保留。"
    continue
  fi
  TMP_DB["$db"]="$tmp"
  echo "[info] $db 在线热备完成（stage）"
done

# --- 2. 其它文件（排除三个库及其 WAL/SHM，它们走上面的热备路径） ---
if command -v rsync >/dev/null 2>&1; then
  rsync -a --delete \
    --exclude 'hermes-agent/' \
    --exclude 'tools/' \
    --exclude 'cache/' \
    --exclude 'installs/' \
    --exclude 'logs/' \
    --exclude '.last-success' \
    --exclude 'state.db' --exclude 'state.db-wal' --exclude 'state.db-shm' \
    --exclude 'kanban.db' --exclude 'kanban.db-wal' --exclude 'kanban.db-shm' \
    --exclude 'shared-state.db' --exclude 'shared-state.db-wal' --exclude 'shared-state.db-shm' \
    "$SRC/" "$DST/" || err "rsync 复制非数据库文件失败"
else
  # 无 rsync 时的降级方案：tar 管道到临时目录再合并
  rm -rf "$DST.new"
  mkdir -p "$DST.new"
  tar --exclude='hermes-agent' --exclude='tools' --exclude='cache' \
      --exclude='installs' --exclude='logs' \
      --exclude='state.db' --exclude='state.db-wal' --exclude='state.db-shm' \
      --exclude='kanban.db' --exclude='kanban.db-wal' --exclude='kanban.db-shm' \
      --exclude='shared-state.db' --exclude='shared-state.db-wal' --exclude='shared-state.db-shm' \
      -cf - -C "$HOME" .hermes | tar -xf - -C "$DST.new" --strip-components=1 \
      || err "tar 复制非数据库文件失败"
  (cd "$DST.new" && tar -cf - .) | (cd "$DST" && tar -xf -) || err "合并非数据库文件失败"
  rm -rf "$DST.new"
fi

# --- 3. 只有全部成功才把热备产物顶上去，并清理残留 WAL/SHM ---
if [ "$failed" = 0 ]; then
  for db in $SQLITE_DBS; do
    [ -n "${TMP_DB[$db]:-}" ] || continue
    mv -f "${TMP_DB[$db]}" "$DST/$db"
    rm -f "$DST/$db-wal" "$DST/$db-shm"
    echo "[info] $db 已就位（原子替换）"
  done
  rm -rf "$STAGE"
  date -Is > "$DST/.last-success"
  echo "backup -> $DST"
  du -sh "$DST"
  exit 0
fi

# 失败：整次作废，明确保留上一份好备份
rm -rf "$STAGE"
echo "[error] 备份未完成：上一份好备份仍原样保留在 $DST（上次成功时间见 $DST/.last-success）" >&2
exit 1
