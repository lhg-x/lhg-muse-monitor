# 2026-10 的 Muse/hatch hook（归档，不要注册）

`definitions/` 和 `scripts/` 是当时从 muse-guardian v2.6.0 留下的 `home-init` 和 `keepalive-tripwire`。它们依赖 Muse/hatch 的 `HATCH_HOOK_RUNTIME`，以及 `/home/hatch/init.sh` 必须 `chmod 700` 才会被执行。

Grok Bot 使用 Auto-review，没有这套运行时。默认安装不会注册这些 hook，也不会把 `init.sh` 放到家目录。现行入口只有 `/workspace/setup/box-init.sh`，说明在 `docs/部署手册.md`。
