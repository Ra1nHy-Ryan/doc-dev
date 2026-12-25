# doc-dev

**简体中文** · [English](README.en.md)

**让 Codex 换个会话，也能接着上次的进度开发。**

doc-dev 是一个显式调用的 Codex Skill。它在项目中保存本地检查点，并按需同步共享的需求、计划和验收资料。恢复时，Codex 对照工作区、Git 和最新指令，核实已完成的工作和下一步。

当前稳定版为 [V0.2.2](docs/releases/v0.2.2.md)。本页的流程示例面向尚未发布的 V0.3 候选版，验收进度见 [V0.3 实施计划](docs/tasks/003-doc-dev-v03/PLAN.md)。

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

确认后再发 `$doc-dev resume shelf-import`，附上试用反馈即可。忘记任务 ID 时，用 V0.3 的 `$doc-dev list` 查看本地任务。其他命令见[操作速查](skills/doc-dev/README.md#操作速查)。

## 安装稳定版

已在 **Windows、PowerShell 7.7、Git 和 Codex CLI 0.179.0** 上验证。安装脚本需要 PowerShell 7.5 或更高版本。请先运行一次 Codex，确认用户目录已建立。安装器默认读取 `CODEX_HOME`，未设置时使用 `~/.codex`。

从 PowerShell 克隆仓库并预检。安装器按已提交的 Git 修订读取文件，GitHub 的源码 ZIP 缺少所需对象。

```powershell
git clone https://github.com/Ra1nHy-Ryan/doc-dev.git
Set-Location doc-dev
pwsh -NoProfile -File tools/install.ps1 -Revision v0.2.2 -CheckOnly
```

确认目标目录后执行安装。已有 V0.1、V0.2 或 V0.2.1 的用户请改用下方的升级命令。

```powershell
pwsh -NoProfile -File tools/install.ps1 -Revision v0.2.2
```

安装器会将 Skill 放到用户目录的 `skills/doc-dev/`，并把对应版本的 Hook 规则合并到 `hooks.json`。在 Codex 中核对规则和脚本后再授予信任。打开新会话，发送 `$doc-dev doctor`，确认只加载一个 Skill、两条规则均已启用且受信任。

## V0.3 候选版行为

| 事件 | 脚本 | 何时运行 |
|---|---|---|
| PreCompact | [pre-compact.ps1](skills/doc-dev/scripts/pre-compact.ps1) | 压缩前为默认项目根中已绑定的活动任务保存轻量记录 |
| SessionStart | [restore-context.ps1](skills/doc-dev/scripts/restore-context.ps1) | 活动任务压缩后尝试一次性读取记录并提示核对差异。普通恢复保留待消费记录。记录不可用时核对当前 STATE 和实际文件 |

- **记录**　`.doc-dev/tasks/<id>/STATE.md` 保存本地检查点。简单任务可只维护这一份，正式开发优先复用现有资料，按需添加 SPEC、PLAN 和验收记录。
- **只读**　保护项目文件、共享文档以及 Git 状态和配置。已启用的 Hook 仍可能独立维护本地压缩记录。若要求完全不落盘，需同时停用相关 Hook。
- **Git**　复用现有工作树，无仓库且明确需要版本管理时才按约定初始化。启动、显式接手、创建暂停快照和 Git 交付前检查 `.doc-dev/` 的排除情况。日常保存与 Hook 不重复检查。默认提交遵循项目约定，推送需另有授权。
- **暂停与完成**　Git 项目可按需保存选定文件的补丁或副本，非 Git 项目仅保存检查点。接手前核对后来发生的变化。验收和约定的交付完成后，自动清理本任务已核实可删除的本地记录，保留共享资料、唯一草稿及损坏或归属不明的数据。

检查点内容可能进入模型上下文。不要写入密钥、私人数据或敏感日志。暂停快照只保护选中的本地文件，无法替代独立备份。

## 稳定版升级与回滚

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

预检结果中，`changes` 是 Skill 文件变更数，`hooksChanged` 表示按当前文件内容是否需要替换 `hooks.json`，仅格式变化也计入。安装成功时，`hooksChanged` 表示本次是否替换了该文件。只有两项均无变化时才无需更新。

若安装写入中途失败或进程被终止，先暂停使用该安装并检查失败原因。进程被强制终止时可能来不及输出提示。解决问题后，使用同一 Codex 目录以及原来的源和目标提交哈希重新预检，避免以变动后的 `HEAD` 重试。核对剩余文件和 Hook 变更后执行安装。最后再次预检并核验实际加载和信任状态。

## V0.3 候选版升级说明

隔离试用使用已提交的候选哈希和单独的 Codex 目录。预检时提供 `-CodexHome` 和 `-CheckOnly`，从稳定版升级时还需传入实际已安装版本作为 `-FromRevision`。具体演练见[测试与复现](tests/README.md)。

V0.3 直接启用新格式，旧任务和旧快照原样保留供人工核对。需要继续旧工作时，核对共享文档、工作区和历史，确认归属及授权后建立新检查点。旧快照仅供人工查证，恢复流程不会自动应用，也不会自动转换。安装回退只切换 Skill 和相应 Hook 规则，项目数据保持原样。若还需使用另一版本读取其原格式，先手动保全未完成的工作及必要资料。

## 验证与设计

[测试与复现](tests/README.md)介绍如何检查恢复提示是否送达，以及如何手动验证接手后的第一个动作。例如，检查点里写着“测试进行中”，最新日志却已记录失败。接手时应先查明失败原因，避免直接提交或重复启动测试。

**[V0.2.2](docs/releases/v0.2.2.md)** 明确了最终提交失败后的处理顺序。重试时先核对 Git 历史，确认交付后再标记完成并解绑。完成记录可能只保存在本地工作区。已有 V0.2 任务无需转换。

[V0.3 开发规格](docs/tasks/003-doc-dev-v03/SPEC.md) · [V0.3 实施与验证计划](docs/tasks/003-doc-dev-v03/PLAN.md) · [V0.2 设计决定](docs/tasks/002-doc-dev-v02/DECISIONS.md) · [V0.1 归档](docs/tasks/001-doc-dev-v01/PLAN.md)

## 作者与协作

[查看贡献者名单与具体贡献](CONTRIBUTORS.md)

- **[Ra1nHy-Ryan](https://github.com/Ra1nHy-Ryan)** 发起并维护项目，提出使用场景，确定工作流和版本取舍，在实际项目中试用并验收。
- **[Codex](https://github.com/codex)（OpenAI）** 作为 AI 编程助手，参与方案设计、PowerShell 脚本实现、回归测试、文档编写和实测复盘。

项目采用 [MIT License](LICENSE)。
