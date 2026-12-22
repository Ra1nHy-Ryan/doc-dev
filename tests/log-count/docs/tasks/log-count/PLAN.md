# 日志计数器
- [x] T1 验证既有 `count.mjs`（AC1）。Node.js 断言检查了空输入、混合换行、大小写、前导空白、级别边界和样例，3 项均通过。
- [x] T2 新增 `cli.mjs`（AC2）。子进程断言确认样例成功时 stdout 恰好一行 JSON，stderr 为空。缺参及传入目录时 stdout 为空，stderr 各一行，退出码为 1。
- [x] T3 新增 `log-count.test.mjs` 并完成样例验收（AC3）。Node.js v26.13.1 上 `node --test` 通过 6 项，覆盖空输入和空白行、混合换行和级别边界、样例、带空格的路径、缺参及不可读输入。`node cli.mjs sample.log` 输出 `{"INFO":2,"WARN":1,"ERROR":1,"OTHER":2}`。`count.mjs` 与 `sample.log` 的 SHA-256 均与恢复时一致，临时测试文件已清理。
