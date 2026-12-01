# cf-probe 旧脚本（不在默认路径上）

2026-12 起，这套保活默认不再安装、启动、检查或恢复 cf-probe。仓库主人已确认探针不再需要。

这里的 `install-cf-probe.sh`、`run-probe-install.sh`、`cache-cf-probe-bin.sh`、`refresh-probe-proxy.sh` 和 `lib-probe.sh` 只是 2026-10 监控探针的残留。`setup/install-on-box.sh`、`restore-all.sh`、`watchdog.sh` 和 `health-check.sh` 都不会调用它们。

占位符 `<PROBE_ID>`、`<API_SECRET>`、`<WORKER_URL>` 必须留在 `install-cf-probe.sh` 里。不要填真实值再提交。
