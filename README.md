# doc-dev

**简体中文** · [English](README.en.md)

**让 Codex 换个会话，也能接着上次的进度开发。**

doc-dev 是一个显式调用的 Codex Skill。它把已确认的需求、验证结果和下一步写进项目目录。恢复时，Codex 会对照 Git、工作区和最新指令，先弄清楚上次停在哪里、哪些事情已经做过，再继续工作。

[使用说明](skills/doc-dev/README.md) · [完整流程](docs/WORKFLOW.md) · [测试与复现](tests/README.md) · [MIT](LICENSE)

## 一次跨会话开发

在项目根目录打开 Codex，依次把这些请求发进聊天框。任务 ID 以 Codex 实际返回的为准。

```text
$doc-dev start 想给离线藏书工具「纸页书架」导入书目。先讨论导入方案，暂时不写代码。

选 CSV。请整理计划，完成列映射预览后停下来给我试用。

$doc-dev pause
```

第二天，在同一目录的新会话里输入以下请求。

```text
$doc-dev resume shelf-import 先核对上次的验证结果，只告诉我下一步，保持暂停。
```

确认后再发 `$doc-dev resume shelf-import`，附上试用反馈即可。忘记任务 ID 时，可以让 Codex 列出 `docs/tasks/` 下的任务。想了解全部八个操作，请看[中文速查表](skills/doc-dev/README.md#八个操作速查)。

## 安装

已在 **Windows、PowerShell 7.7、Git 和 Codex CLI 0.179.0** 上验证。安装脚本需要 PowerShell 7.5 或更高版本。请先运行一次 Codex，确认用户目录已建立。安装器默认读取 `CODEX_HOME`，未设置时使用 `~/.codex`。

从 PowerShell 克隆仓库并预检。安装器从 Git 标签读取文件，GitHub 的源码 ZIP 不含这些对象。

```powershell
git clone https://github.com/Ra1nHy-Ryan/doc-dev.git
Set-Location doc-dev
pwsh -NoProfile -File tools/install.ps1 -Revision v0.2.2 -CheckOnly
```

确认目标目录后执行安装。已有 V0.1、V0.2 或 V0.2.1 的用户请改用下方的升级命令。

```powershell
pwsh -NoProfile -File tools/install.ps1 -Revision v0.2.2
```

安装器会将 [Skill](skills/doc-dev/) 放到用户目录的 `skills/doc-dev/`，并把 [Hook 规则](config/hooks.example.json) 合并到 `hooks.json`。在 Codex 中审核下面的命令，只信任已确认的脚本。打开新会话，发送 `$doc-dev doctor`，确认只加载一个 Skill、两条规则均已启用且受信任。

| 事件 | 脚本 | 何时运行 |
|---|---|---|
| PreCompact | [pre-compact.ps1](skills/doc-dev/scripts/pre-compact.ps1) | 自动或手动压缩前，为当前活动任务记录检查点修订号、Git 基线和指定文件的变化线索 |
| SessionStart | [restore-context.ps1](skills/doc-dev/scripts/restore-context.ps1) | 压缩后或原线程恢复时，提示重读安装版 Skill 和恢复指引，提供经过校验的任务上下文 |

## 项目里会留下什么

- **讨论时**只需 `docs/tasks/<id>/STATE.md`。规划和开发时增加 SPEC 和 PLAN。决策和验证记录按需拆分。
- **交付时**独立新项目会初始化本地 Git 仓库，按已通过验证的里程碑提交。已有项目遵循原约定，默认不推送。
- **暂停时**按需保留未提交的补丁和必要文件。会话绑定、压缩现场和快照放在本机 `.doc-dev/`，应排除在 Git 之外。恢复前先比较差异，保护后来编辑的文件。

检查点内容可能进入模型上下文。不要写入密钥、私人数据或敏感日志。暂停快照只保护选中的本地文件，无法替代独立备份。

## 升级与回滚

在克隆仓库的 `main` 分支执行以下命令。已有克隆先运行 `git pull --ff-only --tags` 获取发布标签。每次操作都可以先加 `-CheckOnly` 查看变更。

| 场景 | 命令 |
|---|---|
| 从 V0.2.1 升级 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.2.1 -Revision v0.2.2` |
| 从 V0.2 升级 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.2 -Revision v0.2.2` |
| 从 V0.1 升级 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.1 -Revision v0.2.2` |
| 从 V0.2.2 回退至 V0.2.1 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.2.2 -Revision v0.2.1` |
| 从 V0.2.2 回退至 V0.2 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.2.2 -Revision v0.2` |
| 从 V0.2.2 回退至 V0.1 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.2.2 -Revision v0.1` |

安装器按版本清单核对文件，保留无关文件和规则。遇到未识别的本机修改时先核对差异。切换版本后重新检查 Hook。V0.1 只保留 SessionStart，可用 `git show v0.1:tests/probe.mjs | node --input-type=module` 检查。

旧任务在明确接手并保存新检查点时按需升级。回滚安装不会回退项目数据。V0.1 无法解析新版 JSON 检查点，已升级的任务建议继续用 V0.2 接手。

## 验证与设计

[测试与复现](tests/README.md)介绍如何检查恢复提示是否送达，以及如何手动验证接手后的第一个动作。例如，检查点里写着“测试进行中”，最新日志却已记录失败。接手时应先查明失败原因，避免直接提交或重复启动测试。

**[V0.2.2](docs/releases/v0.2.2.md)** 明确了最终提交失败后的处理顺序。重试时先核对 Git 历史，确认交付后再标记完成并解绑。完成记录可能只保存在本地工作区。已有 V0.2 任务无需转换。

[设计决定](docs/tasks/002-doc-dev-v02/DECISIONS.md) · [开发规格](docs/tasks/002-doc-dev-v02/SPEC.md) · [验收记录](docs/tasks/002-doc-dev-v02/PLAN.md) · [V0.1 归档](docs/tasks/001-doc-dev-v01/PLAN.md)

## 作者与协作

[查看贡献者名单与具体贡献](CONTRIBUTORS.md)

- **[Ra1nHy-Ryan](https://github.com/Ra1nHy-Ryan)** 发起并维护项目，提出使用场景，确定工作流和版本取舍，在实际项目中试用并验收。
- **[Codex](https://github.com/codex)（OpenAI）** 作为 AI 编程助手，参与方案设计、PowerShell 脚本实现、回归测试、文档编写和实测复盘。

项目采用 [MIT License](LICENSE)。
