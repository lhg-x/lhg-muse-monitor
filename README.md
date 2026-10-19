# lhg-muse-monitor

Muse 沙盒监控 + 保活 + 外联审批自动化的部署实战记录。

**这是什么**：2026-10-18 在 Muse 沙盒上按 [muse-guardian](https://github.com/bytehola/muse-guardian)（v2.6.0）技能完整部署了一遍的**实战记录**。下次拿到一台新机器，照着 `docs/部署全记录.md` 走一遍，就能复现出当前这套配置。

**包含什么**：
- `setup/` — 9 个保活/恢复脚本（已脱敏，密钥处为占位符）+ `refresh-probe-proxy.sh`（探针代理保鲜，见部署加固建议）
- `hooks/` — 平台 hook 探针与开机钩子的定义和脚本
- `hooks/` — 平台 hook 探针与开机钩子的定义和脚本
- `init.sh.template` — 开机钩子入口模板（部署时改名为 `/home/hatch/init.sh`，权限 700）
- `docs/部署全记录.md` — 从零到上线的完整过程：每一步做了什么、为什么这么选、踩了哪些坑
- `docs/配置清单.md` — 所有配置项、参数、文件位置（不含密钥值）
- `docs/运维手册.md` — 日常巡检、恢复、排障命令
- `docs/部署加固建议.md` — 2026-10-19 二次部署实战的新发现与加固建议（建议形态，合入待定）

**当前线上状态**（2026-10-18 部署完结时）：
| 组件 | 状态 |
|---|---|
| MuseAutoApprove（外联审批自动批准） | ✅ 常驻运行，策略 A（永久允许） |
| CF Server Monitor 探针 | ✅ `sandbox-main` 在线（HTTP 上报模式） |
| Layer 1 沙盒内看门狗 | ✅ cron 每分钟巡检 |
| Layer 2a 平台 hook 探针 | ⚠️ 定义已启用，待平台侧调度 |
| Layer 2b 开机钩子 | ✅ 已验证触发 |
| Hermes 微信机器人 | ⏭️ 用户决定跳过 |

**密钥纪律**：本仓库不含任何真实密钥。`setup/install-cf-probe.sh` 中的 `<PROBE_ID>`、`<API_SECRET>`、`<WORKER_URL>` 部署时替换。真实密钥只存于：目标机器 `~/workspace/setup/install-cf-probe.sh`（600）、Cloudflare Worker 的 `API_SECRET`。
