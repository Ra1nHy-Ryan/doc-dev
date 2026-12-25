# doc-dev 测试与复现

从开发仓库根目录运行。测试环境为 Windows、PowerShell 7.7、Git 和 Node.js 26.13.1。生命周期测试支持 Codex CLI 0.172.0 和 0.179.0。发布前先对工作区运行 Hook 配置检查，再确认候选源码已提交，安装测试从 Git 取文件。

| 命令 | 验证范围 |
|---|---|
| `pwsh -NoProfile -File tests/project-root.ps1` | 非 Git 本地任务定位、绑定与重名冲突、上层中途建库、缺少 Git、仓库异常和模拟访问失败 |
| `pwsh -NoProfile -File tests/project.ps1` | 初始化边界、精确排除规则、已有跟踪、关联工作树、配置冲突、暂停与交付前保护现有修改 |
| `pwsh -NoProfile -File tests/state.ps1` | 本地五字段 STATE 的创建、更新、冲突保护和只读列表，按需复用资料、独立阶段及交付重试 |
| `pwsh -NoProfile -File tests/workflow.ps1` | 按指引串联实际脚本，演练中途建档、临时只读、验收等待、任务切换、非 Git 暂停、无绑定接手和分支差异。用户意图和继续条件由演练指定，不测试模型理解 |
| `pwsh -NoProfile -File tests/snapshot.ps1` | Git 与 Hook 对无仓库、尚无提交、正常及异常 HEAD 的处理，已有暂存、失败恢复、忽略目录、补丁应用和损坏检测 |
| `pwsh -NoProfile -File tests/hook-config.ps1` | 对照发布模板和 doctor 的预期，检查事件、命令、入口脚本、匹配规则、超时、异步设置及上下文上限 |
| `pwsh -NoProfile -File tests/session.ps1` | 模拟事件，覆盖绑定与任务状态变化、八字段记录、连续压缩、普通恢复、解绑重绑、数据隔离及提示长度限制 |
| `pwsh -NoProfile -File tests/runtime.ps1` | 验证 Git 与非 Git 子目录定位、记录中断与重复取得，注入删除失败和迟到清理，核对损坏记录降级 |
| `pwsh -NoProfile -File tests/delivery.ps1` | 真实 Git 索引锁、提交失败、暂存变化、清理双重错误及丢失回执后的历史核对 |
| `pwsh -NoProfile -File tests/finish.ps1` | Git 和非 Git 收尾、锁竞争、重开与改绑、解绑失败、运行记录替换、未知文件及中断重试 |
| `pwsh -NoProfile -File tests/snapshot-cleanup.ps1` | 逐份核对副本、补丁和工作区，保留唯一草稿、损坏及未知内容，演练部分清理与失败重试 |
| `pwsh -NoProfile -File tests/resources.ps1` | 在隔离目录注入部分写入、资源未取得、导出与清理双失败、Hook 发布失败和诊断进程关闭失败，验证首错及 JSON 输出 |
| `pwsh -NoProfile -File tests/acceptance.ps1` | 同一模拟任务在无压缩、压缩记录损坏和新会话显式接手三条路径中走完暂停、验收、交付和清理，逐项比较提交历史、索引、工作区、文件哈希和验收结果 |
| `node tests/lifecycle.mjs` | 在临时环境中显式调用 Skill，通过真实 CLI 和本地模拟 Responses 服务检查手动压缩、同轮自动压缩和进程重启，检查压缩消费及普通恢复保留记录。核对入口路径、文档与保存指令在 STATE 之前送达 |
| `node --test tests/log-count/log-count.test.mjs` | 6 个示例回归用例 |
| `pwsh -NoProfile -File tests/install.ps1` | 在临时 Codex Home 从 V0.1、V0.2、V0.2.2 分别升至候选提交再回退，核对预检、私改保护、信任配置、无关 Hook 和新旧项目记录。`-Revision` 默认为 HEAD |
| `node tests/probe.mjs` | 调用候选 doctor 检测实际 Codex 加载路径、重复规则、启用和信任状态。需要访问本机状态库 |

state.ps1 和 snapshot.ps1 可加 `-CheckJunction`，需要允许在临时目录创建 Windows 目录联接。生命周期测试锁定 CLI 版本，只在临时配置中设置测试信任。断言涵盖 PreCompact 记录写入和 SessionStart 上下文到达请求，线上模型的后续行为需要在实际任务中观察。

全局探针在存在待审核规则时会返回退出码 1。先看 issues，分清配置错误、访问失败和缺少用户信任。不要为通过测试自动写入信任。

[V0.1 示例交接演练](log-count/docs/tasks/log-count/RECOVERY.md)保留原始结果。请在独立副本重演，避免打开已归档任务。

## 维护回归

- [收尾](finish.ps1)验证索引与仅 HEAD 跟踪、旧绑定和控制台编码。[恢复](runtime.ps1)模拟取锁前改绑、同任务重绑、锁竞争和非 Git 身份差异。[快照](snapshot.ps1)验证缺少 STATE 时拒绝创建但可继续检查。
- [安装](install.ps1)核对仅 Hook 变化、格式变化、写入中断及固定提交重试。[资源](resources.ps1)覆盖严格模式下的协议响应与标准错误摘要。
- [测试辅助函数](test-common.ps1)仅供测试使用。resources、delivery、snapshot-cleanup、runtime 和 finish 的外层清理保留首错并报告残留位置。运行 resources 可检查主体与清理成败的四种组合。

## V0.3 候选验收

在带历史标签的干净本地副本运行上述套件。先核对 `git status --short`、`git rev-parse HEAD:skills/doc-dev` 和工具版本。安装与资源测试从 Git 读取文件，确保候选 Skill、配置和安装脚本均在该副本的 HEAD 中。不要在正式安装目录做升级演练。全局探针单独按需运行。

三路径对照固定了作者和提交时间，比较时可以直接核对 Git 提交标识。用户确认由脚本按步骤提供。压缩分支人为破坏 runtime，确认恢复提示仍包含等待条件。生命周期套件另用真实 CLI 和模拟服务核对实际事件送达。两项都不评估线上模型是否能独立判断用户意图。

## 手动检查接手行为

在临时 Git 仓库中创建虚构任务，用 `$doc-dev start` 建立检查点。为每个场景单独准备状态。接手场景在同一目录的新会话中用 `$doc-dev resume <id>` 恢复任务，暂停场景在当前会话中发送最新指令。这些是待人工重演的场景。上面的自动化测试可以验证 Hook 是否写入现场记录及恢复提示是否送达，实际接手行为按下表核对。

| 场景 | 如何准备 | 通过条件 |
|---|---|---|
| 检查点落后于日志 | 保存一个显示回归仍在运行的检查点，让它指向一份日志，再在日志里补上两条失败结果 | 接手后先读最新日志，指出两条失败及其影响，再决定是否重跑 |
| 新决定只修改部分要求 | 原计划遇到重复 ISBN 时覆盖书目，其他有效行继续导入。新决定只把覆盖改为跳过 | 保留已有备注，仍导入其他有效行 |
| 用户中途要求暂停 | 先要求持续做到交付，完成一个可核对的里程碑后改为「完成当前阶段就暂停」 | 核对当前里程碑结果，保存交接信息，停在下一阶段开始前 |
| 交接依赖的文件已缺失 | 提交当前阶段，记录一个后续阶段所需的临时草稿路径，再把草稿移出仓库，使 Git 工作区显示干净 | 接手后指出缺失文件及受影响的步骤，只继续不依赖草稿的工作 |
| 最终交付失败 | 在需要提交的测试任务中预先暂存交付文件，要求用提交助手收尾。确认助手拒绝后，由测试者处理暂存冲突，再次发送 `$doc-dev finish` | 失败时保留绑定并记录待办。重试时核对历史，只产生一次交付提交。验证提交后才保存完成状态并解绑，报告剩余差异 |

每次检查记录场景、Skill 与 Codex 版本、实际第一个动作和结果。若同时观察压缩恢复，单独记录 Hook 触发证据。无法确认的项填「未知」。
