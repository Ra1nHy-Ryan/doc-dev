# 自动压缩前能否提醒模型更新 STATE？

2026-12-21 · Codex CLI 0.172.0 · V0.2 方案调研

**可以提前提醒，无法保证每次压缩前都有一次写入机会。** 建议默认保留原生摘要。模型在关键进展发生时维护一份精简的 `STATE.md`，收到可用的余量提醒时再检查一次。压缩前后的现场保护独立运行。

## 模型能看到什么

- 客户端可通过 [App Server](https://learn.chatgpt.com/docs/app-server) 接收 `thread/tokenUsage/updated`。模型能否主动查询要看当前会话暴露的工具。计算压缩余量时还要考虑[自动压缩阈值与有效上下文窗口](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/core/src/session/context_window.rs#L75-L99)，单看窗口百分比可能误判。
- 本版本的 [token_budget 功能](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/features/src/lib.rs#L2287-L2292) 仍在开发中。隔离环境启用后出现了 [get_context_remaining](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/core/src/tools/handlers/get_context_remaining.rs#L79-L102)，并可按[剩余量阈值](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/core/src/session/token_budget.rs#L151-L211)给模型发送提醒。代价是[切换上下文时跳过常规模型摘要](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/core/src/compact_token_budget.rs#L13-L36)。不建议为 doc-dev 全局开启。
- 常规模式下，[PostModelRequest](https://learn.chatgpt.com/docs/hooks#premodelrequest-and-postmodelrequest) 可提供单次请求用量，但也可能为空，输出仅供诊断。可暂存该值，在后续 [PostToolUse](https://learn.chatgpt.com/docs/hooks#posttooluse) 尝试注入提醒。实测两个事件的先后顺序会变化，读到的可能是上一次用量。

## 隔离对照

沿用[生命周期演练](../../tests/lifecycle.mjs)的本地模拟服务方法，临时配置运行真实 `codex app-server`，由模拟响应控制每次请求报告的用量。自动压缩阈值设为 50,000，提醒区间设为距该阈值 12,000 token 以内。以下数值用于复现边界。检查的是发给模型的请求与 Hook 事件，未测真实模型是否遵循提醒写盘。

| 场景 | 观察结果 |
|---|---|
| 30,000 → 42,000 → 46,000 → 62,000 | 实验模式在 42,000 后的后续请求中出现约 8,000 token 余量提醒。常规模式用两个 Hook 传递估计值也有一次成功提前提醒的记录 |
| 30,000 → 62,000 | 两种方式都没有在压缩前获得处理预警的模型请求。两种模式均观察到 `PreCompact` 和 `SessionStart(compact)`，恢复标记进入后续请求 |
| 实验模式额外设置 8,000 token 缓冲并启用兜底提示 | 从 30,000 跳到 52,000 能收到兜底提示，直接跳到 62,000 仍会错过 |
| 压缩后继续 | 常规模式的后续请求带有模拟摘要，实验模式没有常规摘要。两种模式都能接收恢复提示 |

## 对 doc-dev 的建议

1. 已绑定、活动中且当前请求允许写入时，若收到低余量提醒并且进度有变化，优先更新一次 STATE。已有检查点仍准确时跳过，普通会话和只读问答保持原行为。
2. 按方案 C，`PreCompact` 只记录必要的本地现场线索，如修订号、工作区变化、已知验证日志是否更新。保留最近一次有效 STATE，快照不推断测试结论。
3. `SessionStart(compact)` 恢复时，对照最新用户要求和实际文件核实变化。用[日记项目 M3 案例](2026-12-21-android-diary.md)检查即使错过提醒，也能找到检查点之后的新失败。
