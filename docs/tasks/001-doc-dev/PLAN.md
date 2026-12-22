# V0.1
- [x] T1 建立开发文档和验收标准
- [x] T2 创建 Skill、绑定与恢复脚本（AC1、AC2）
- [x] T3 独立恢复演练及负向测试（AC2、AC5）
- [x] T4 安装、检查信任状态和真实生命周期（AC3、AC4）
- [x] T5 对照验收并记录剩余限制
- [x] T6 用户审核后复核全局信任并归档（AC3）

## 验收记录 · 2026-12-15
| 验收项 | 结果 | 证据 |
|---|---|---|
| AC1 | 通过 | quick_validate 通过。skills/list 返回 user、enabled。工作区与安装目录 14 个文件 SHA-256 一致。 |
| AC2 | 通过 | pwsh -NoProfile -File tests/session.ps1 对安装版通过。覆盖跨线程、重复绑定、非法路径、暂停、完成、解绑、缺文档、损坏状态和绑定。 |
| AC3 | 通过 | 用户审核后，node tests/probe.mjs 退出码 0。全局 SessionStart 匹配 compact 和 resume，enabled=true、trustStatus=trusted。 |
| AC4 | 隔离实测通过 | node tests/lifecycle.mjs 使用 CLI 0.172.0 和本地模拟 Responses，三次运行均在手动压缩、同轮自动压缩、重启恢复后的请求中发现对应 developer 消息。未验证真实桌面端模型行为。 |
| AC5 | 通过 | 独立临时 Git 项目恢复过期检查点，复核已暂存的 -AsJson，只补充 -IncludeInfo。四种组合通过，用户修改、暂存内容、未跟踪文件未变，完成后解绑。 |
