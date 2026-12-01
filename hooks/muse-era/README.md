# Muse 时代的平台 hook（不要在 Grok Bot 上注册）

这里的 `home-init.json`、`keepalive-tripwire.json` 和两份脚本是 2026-10 从 muse-guardian v2.6.0 落下来的。它们依赖 Muse/hatch 的运行时：

- 脚本必须 `source "${HATCH_HOOK_RUNTIME:?}"`，再调用 `silent` / `wake`
- 平台轮询 `/home/hatch/hooks/definitions/`
- `/home/hatch/init.sh` 要 `chmod 700` 才会在启动时执行

Grok Bot 的公开文档没有这套接口，也没有 `HATCH_HOOK_RUNTIME`。把这些 JSON 抄到现在的电脑上，不会让平台每 10 秒跑一次检查。

现行入口是 `/workspace/setup/box-init.sh`，说明在 `docs/部署手册.md`。
