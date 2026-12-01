# lhg-muse-monitor

Grok Bot 电脑上的监控和保活部署记录。产品以前叫 Muse，2026-10 的原始记录按 Muse 沙盒来写。这个分支按现在的 Grok Bot 电脑改过路径和启动方式。

**下次拿到一台新的 Grok Bot 电脑，按 [`docs/部署手册.md`](docs/部署手册.md) 做。** 不要按 `docs/部署全记录.md` 里的 `/home/hatch` 和 hatch hook 重装。那份是 2026-10-18 的历史。

## 和 Muse 时代相比，实际改了什么

| | 2026-10 Muse 沙盒 | 现在的 Grok Bot 电脑 |
|---|---|---|
| 持久化脚本放哪 | `/home/hatch/workspace/setup` | `/workspace/setup`。官方文档要求持久化项目文件放在 `/workspace` |
| 家目录 | `/home/hatch`，当时以 root 运行 | 论坛里的工作人员写过 `/home/box`。脚本优先认这个目录，没有就用当前 `$HOME` |
| 开机谁来跑恢复 | 平台执行 `/home/hatch/init.sh`（必须 `chmod 700`） | 没有这条约定。入口是 `/workspace/setup/box-init.sh`，要有人调用它 |
| 谁在沙盒外每 10 秒做检查 | hatch hook `keepalive-tripwire`（健康时不耗模型） | Grok Bot 文档里没有这套 hook。后盾是一个 routine，每次运行都会消耗用量 |
| 机器醒着时谁每分钟巡检 | cron | 有 cron 就用 cron；没有就用本机 `watchdog-loop.sh`。不假设一定有 systemd |
| 外联审批 | MuseAutoApprove 连 `hatch.metaaivm.com` | 默认不启动。Grok Bot 的审批是 Auto-review，没有同一套可调用的接口 |
| 电脑闲下来 | 当时按「沙盒一直开着」来设计 | 官方说明：闲置电脑会自动休眠，休眠不是删除。休眠期间探针报不了上线，这是预期 |

架构还是：探针上报、本机看门狗、恢复脚本、一份操作文档。变掉的是「谁在电脑被换掉之后把恢复跑起来」。

## 仓库里有什么

- `setup/` — 恢复、看门狗、探针安装、shell hook 的安装脚本。密钥是占位符
- `hooks/scripts/box-shell-hook.sh` — 写进 `~/.bashrc` 的入口，平时立刻返回
- `hooks/routine-prompt.md` — 交给 Bot 用来创建 routine 的指令
- `hooks/muse-era/` — 2026-10 的 `home-init` / `keepalive-tripwire` 定义。Grok Bot 上不要注册
- `init.sh.template` — 和 `setup/box-init.sh` 同一份入口，不再安装成 `/home/hatch/init.sh`
- `docs/部署手册.md` — 现行步骤
- `docs/部署全记录.md` — 2026-10 Muse 实战记录（历史）
- `docs/配置清单.md`、`docs/运维手册.md`、`docs/部署加固建议.md`

## 密钥

仓库里没有真实探针 ID、API secret 或 Worker URL。`setup/install-cf-probe.sh` 里的 `<PROBE_ID>`、`<API_SECRET>`、`<WORKER_URL>` 只在电脑上的副本里替换，权限 `600`。不要把填好的文件提交回来。
