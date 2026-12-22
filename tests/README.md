# V0.2.1 测试与复现

从开发仓库根目录运行。验收环境为 Windows、PowerShell 7.7、Git、Node.js 26.13.1 和 Codex CLI 0.172.0。发布测试从 Git 取文件，先确认候选源码已提交。

| 命令 | 验证范围 |
|---|---|
| `pwsh -NoProfile -File tests/state.ps1` | JSON 类型、修订冲突、文件完整性、旧版接手和阶段独立 |
| `pwsh -NoProfile -File tests/snapshot.ps1` | 临时仓库、已有暂存、失败恢复、忽略目录、补丁实际应用和损坏检测 |
| `pwsh -NoProfile -File tests/session.ps1` | 模拟事件，覆盖新旧格式、不同阶段、工作区同名文件、绑定隔离、静默、异常及注入长度限制 |
| `node tests/lifecycle.mjs` | 在临时环境中显式调用 Skill，通过真实 CLI 和本地模拟 Responses 服务检查手动压缩、同轮自动压缩和进程重启。核对入口路径、文档与保存指令在 STATE 之前送达 |
| `node --test tests/log-count/log-count.test.mjs` | 6 个示例回归用例 |
| `pwsh -NoProfile -File tests/install.ps1` | 临时从 V0.1 和 V0.2 分别升至 HEAD 再回退，核对私改保护、用户信任提示、文件和 Hook 配置。可用 `-Revision v0.2.1` 指定版本 |
| `node tests/probe.mjs` | 调用候选 doctor 检测实际 Codex 加载路径、重复规则、启用和信任状态。需要访问本机状态库 |

前两个测试可加 `-CheckJunction`，需要允许在临时目录创建 Windows 目录联接。生命周期测试锁定 CLI 版本，只在临时配置中设置测试信任。断言涵盖 PreCompact 记录写入和 SessionStart 上下文到达请求，线上模型的后续行为需要在实际任务中观察。

全局探针在存在待审核规则时会返回退出码 1。先看 issues，分清配置错误、访问失败和缺少用户信任。不要为通过测试自动写入信任。

[V0.1 示例交接演练](log-count/docs/tasks/log-count/RECOVERY.md)保留原始结果。请在独立副本重演，避免打开已归档任务。
