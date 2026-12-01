# lhg-muse-monitor

Grok Bot 电脑上的保活部署。产品以前叫 Muse。2026-10 的原始记录按 Muse 沙盒来写，只作历史。

**下次拿到一台新的 Grok Bot 电脑，按 [`docs/部署手册.md`](docs/部署手册.md) 做。** 不要按 `docs/部署全记录.md` 重装。那份不是现行步骤，也不再要求装 cf-probe。

## 现在默认有什么

电脑醒着的时候，cron 每分钟跑 `watchdog.sh`。没有 cron 才用 `watchdog-loop.sh`，两者不同时跑。`~/.bashrc` 的 shell hook 默认开着，另外保留一个每 2 小时的 routine 当后盾。

默认不做：

- 不装 cf-probe。旧脚本在 `archive/cf-probe/`，安装和恢复都不会调用。
- 不装 sshd（安装时创建 `.skip-sshd`）。要启用就删掉这个文件。
- 不装 Hermes（`.skip-hermes`）。标记还在时，看门狗也不扫描、不启动网关。
- 不跑 MuseAutoApprove，不注册 hatch hook。旧定义在 `archive/muse-era/`。Grok Bot 的审批是 Auto-review。

## 和 2026-10 相比

| | 2026-10 Muse 沙盒 | 现在 |
|---|---|---|
| 脚本放哪 | `/home/hatch/workspace/setup` | `/workspace/setup` |
| 家目录 | `/home/hatch` | 优先 `/home/box` |
| 谁触发恢复 | 平台执行 `/home/hatch/init.sh`（chmod 700） | `/workspace/setup/box-init.sh`，由 shell hook、routine，或可选的 Enterprise Team Setup 调用 |
| 对外监控 | cf-probe | 不再使用 |
| 每分钟巡检 | cron | 有 cron 就用 cron，否则用本机循环 |
| 审批 | MuseAutoApprove | 不安装。用 Auto-review |

## 仓库里有什么

- `setup/` — 恢复、看门狗、健康检查、安装脚本
- `hooks/scripts/box-shell-hook.sh` — 写进 `~/.bashrc` 的入口
- `hooks/routine-prompt.md` — 每 2 小时 routine 的指令
- `archive/cf-probe/`、`archive/muse-era/` — 已退出默认路径的旧脚本和 hook
- `docs/部署手册.md` — 现行步骤
- `docs/部署全记录.md` — 2026-10 历史
- `docs/配置清单.md`、`docs/运维手册.md`、`docs/部署加固建议.md` — 对照现行手册的清单、巡检和当时的加固记录

仓库里没有真实探针 ID、API secret 或 Worker URL。归档的 `install-cf-probe.sh` 仍是占位符，不要填上再提交。
