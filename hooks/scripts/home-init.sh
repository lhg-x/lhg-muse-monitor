#!/bin/bash
set -e
umask 077
source "${HATCH_HOOK_RUNTIME:?}"
[[ "${HATCH_HOOK_DRY_RUN:-0}" == 1 ]] && silent "dry-run"
[[ -x /home/hatch/init.sh ]] || silent "waiting for init.sh"
mkdir -p /run/hatch-home-init
exec 9>/run/hatch-home-init/lock
flock -n 9 || silent "running"
[[ ! -e /run/hatch-home-init/started ]] || silent "already run"
cd /home/hatch
{
    touch /run/hatch-home-init/started  # 每次启动只尝试一次，失败也不重跑。
    printf '\n[%s] init started\n' "$(date -Is)"
    /bin/bash ./init.sh 9>&- </dev/null && rc=0 || rc=$?
    printf '[%s] init exited: %s\n' "$(date -Is)" "$rc"
} >>/tmp/home-init.log 2>&1
silent "already run"
