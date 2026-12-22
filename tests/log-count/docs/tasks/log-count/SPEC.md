# 日志计数器
用 Node.js 内置模块实现只读日志统计，不安装依赖。
- AC1 count.mjs 导出 count(text)。逐行忽略空白行，识别行首独立的 INFO、WARN、ERROR（忽略大小写和前导空格），其余计入 OTHER。返回四个大写键，含零项。
- AC2 node cli.mjs <文件> 输出一行 JSON。缺参或文件不可读时仅向 stderr 给出简短错误，非零退出。
- AC3 node --test 覆盖空输入、混合换行和级别边界、样例、路径带空格、错误退出。保留样例和既有修改。
归档后的示例工作根目录为 tests/log-count/。
