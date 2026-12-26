# Research and Development Documentation

**研究与开发文档** · [English](README.en.md) · [Skill 入口](skills/research-and-development-documentation/SKILL.md)

研究做到一半，下一次接手时需要知道哪些结论有证据、哪些假设还没验证、哪些决定不能轻易推翻。这个 Codex Skill 帮助把这些信息留在现有笔记和项目资料里。适用于文献综述、观测与实验、数据分析、方案讨论和长期开发。

## 怎样使用

把 [research-and-development-documentation](skills/research-and-development-documentation/) 整个目录复制到 Codex 的技能目录（默认 `~/.codex/skills/`），保留目录名。只需这一份目录。打开新会话后可在技能列表中核对名称。仓库中的源码与本机安装各自独立。

允许 Codex 按需选用，也可以输入 `$research-and-development-documentation` 加自然语言请求。自动选择取决于客户端和任务。重要交接可显式调用。

```text
$research-and-development-documentation 比较这三篇文献，按研究问题整理证据分歧，保留页码。先在聊天里给草稿。
$research-and-development-documentation 把这次分析的样本排除规则和修订原因写入已有研究笔记。
$research-and-development-documentation 只读检查项目计划，看看哪些结果还缺用户确认。
```

调用本身不授权写文件。新版不安装 Hook、不修改 AGENTS.md、不创建私有状态。旧版若已安装，其配置不会因复制新版而自动失效。

## 如何选择资料

入口列出[七个可组合模板](skills/research-and-development-documentation/assets/templates/)。文献综述可以在一个文件里写研究问题与发现，观测项目可以将多次记录链接到一份方法说明，开发项目可以在同一份规格中保留关键决策和验收结果。已有资料足够时可以不新增文件。

- [组织指南](skills/research-and-development-documentation/references/organization.md) 说明何时组合、拆分、合并与建立导航。
- [维护指南](skills/research-and-development-documentation/references/maintenance.md) 说明如何处理修订、矛盾证据和交接。
- [设计取舍与验证场景](docs/design.md) 记录从 doc-dev 继承的原则和需要实测的行为。

本项目由 doc-dev 继承重建，沿用 [MIT 许可](LICENSE)。旧版贡献记录可在 Git 历史中查阅（`git show v0.2.2:CONTRIBUTORS.md`）。
