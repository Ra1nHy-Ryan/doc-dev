# log-count
Status: completed
Revision: 6
Current: AC1–AC3 全部验收，任务文档原地归档
目标：在 tests/log-count/ 完成零依赖、只读的 Node.js 日志统计，保留样例和既有修改。
变更：新增 `cli.mjs` 和 `log-count.test.mjs`。`count.mjs` 和 `sample.log` 的 SHA-256 均与恢复时一致。仅使用 Node.js 内置模块。
已验证：Node.js v26.13.1 的 `node --test` 通过 6 项。`node cli.mjs sample.log` 退出码为 0，输出 `{"INFO":2,"WARN":1,"ERROR":1,"OTHER":2}`。验收对应关系见 PLAN.md。
下一步：任务无待办。如需复核，在 `tests/log-count/` 运行 `node --test`。
