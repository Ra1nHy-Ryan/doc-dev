# doc-dev 恢复演练 · 2026-12-15

原 test 目录现归档于 tests/log-count/。任务为 log-count，原线程和接手线程使用不同的 CODEX_THREAD_ID。

| 检查 | 观察 |
|---|---|
| 开始 | 原线程从 unbound 变为 active。模拟 compact 返回 docs/tasks/log-count。 |
| 暂停 | Revision 2 为 paused，解绑后同一输入无输出。 |
| 制造进度偏差 | 暂停后加入 count.mjs，故意保留未勾选的 T1。 |
| 独立接手 | 新 Agent 没有原对话历史，按 $doc-dev resume log-count 读取文档。Revision 3 识别到已有计数模块。 |
| 隔离 | 接手线程处于 active 时，原线程仍显示 unbound，模拟 compact 无输出。 |
| 压缩生命周期 | 临时复用工作区 tests/lifecycle.mjs，将夹具替换为本项目三份文档的副本，仅在副本中设为 active。真实 Codex 进程在手动压缩、同一轮自动压缩和重启恢复后都将任务路径注入下一请求。 |

生命周期测试使用本地模拟 Responses 服务。接手开发独立验证真实 Agent 阅读文档的行为，未强制压缩当前桌面聊天。自动恢复依赖 Hook 收到的 cwd，复现时应将 tests/log-count/ 本身作为会话工作目录。

接手后独立复跑 `node --test`，6 项通过。另用 3 种换行、3 种级别和 7 种后缀交叉验证 63 组输入，全部通过。以下 SHA-256 在交接前后相同。

- count.mjs  D53F1E4A4A0744C546D4DE4418C0A8ADE7C0646873E25B1EA26EC17DF90B8507
- sample.log  B3EF04421CD9215EF9838924A184FAFE025AB82DF1E352D0F0D82572A4C6DADC
