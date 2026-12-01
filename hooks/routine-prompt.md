# Grok Bot routine 指令

把下面这一段原样发给**要负责巡检的那个 Bot**。官方的创建方式是在对话里说清楚时间和要做的事，然后在 Bot 详情的 Routines 里核对 When to run。不要改成更密的频率，除非你在自己的界面上确认 When to run 真的按那个频率保存了。文档里出现过的说法包括 “every 2 hours”；更短的间隔没有在官方说明里写死，这里不假设。

每次 routine 都会起一轮 Bot，健康时也花用量。这和 Muse 时代「健康时只跑 shell、不耗模型」的 hook 不是一回事。

```text
每 2 小时做一次这台 Grok Bot 电脑的保活巡检。只在这台云电脑上执行，不要在我自己的 Mac 或 Windows 上执行。

运行：
bash /workspace/setup/box-init.sh --caller routine

它会打印 health_exit= 和一个数字。

health_exit=0：什么都不要说，不要写记忆，不要改启动文件。
其他情况：用一两句中文说明哪一项没起来。可以看 /workspace/setup/logs/restore.log 和 /workspace/setup/logs/box-init.log 的最后几行，但不要复述 install-cf-probe.sh 里的探针 ID、密钥或 Worker 地址，也不要复述代理 URL。不要反复重试。不要编辑 ~/.bashrc 或 ~/.profile。
```
