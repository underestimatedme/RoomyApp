# Roomy Core 与免费命令行

这是 Roomy 的独立核心/CLI 源码包，包含完整命令行工作流和相关测试。Roomy 自有源码采用 GPL-3.0-only。完整条款见 LICENSES/GPL-3.0-only.txt，许可范围见 docs/licensing.md。

需要 macOS 14+ 和 Apple Command Line Tools，支持 Apple Silicon 与 Intel。

```sh
bash app/tools/build-cli.sh
./app/build/roomy --help
./app/build/roomy disk ~/Downloads --files --json
bash app/tools/install-cli.sh
```

构建不需要 GUI 文件、图标、购买或激活。使用说明见 docs/cli.md。
清理、卸载、恢复默认只预览；执行需要明确选择与确认，沿用原生保护。
移入同卷废纸篓不等于释放磁盘空间。

运行核心与 CLI 回归（仅使用生成样本处理文件）：

```sh
python3 app/tests/run-reliability.py --core-only
ROOMY_CLI_PATH=app/build/roomy python3 app/tests/cli-integration-test.py
```

完整图形产品为 Roomy 腾地儿，包含直接下载版和独立 Mac App Store 目标，其自有源码同样采用 GPL-3.0-only。核心与 CLI 可从 [Roomy CLI 仓库](https://github.com/underestimatedme/Roomy) 独立构建。
