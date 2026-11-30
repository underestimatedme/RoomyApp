# Roomy 分发与维护

Roomy 的自有图形应用、Mac App Store 目标、核心与免费 CLI 采用 GPL-3.0-only。免费 CLI 的正式双架构签名、公证与匹配源码打包使用 `app/tools/package-release-cli.py`；当前操作员构建机需为已安装 Rosetta 的 Apple Silicon，以实际执行验证两个架构。

独立 CLI 源码包采用 `app/tools/package-cli.py` 的文件清单，包括核心、命令行和配套的构建及测试文件。

## GUI 许可

本版本使用 `RoomyAccessMode=free`，扫描与清理可直接使用。启用历史试用与激活模式的发行方需要关闭免费模式，并 `RoomyDistribution=release` 和 32 字节 Ed25519 公钥 `RoomyLicensePublicKey`。缺失配置时拒绝收费操作。普通开发构建不激活付费限制。启用试用模式的 GUI 提供 7 天试用，到期后扫描与处理需激活；恢复、权限设置和免费 CLI 不受影响。

运营工具 `app/tools/license-issuer.swift` 的 `public-key` 命令生成或读取钥匙串中的签发密钥，并只输出公钥。`issue annual` / `issue lifetime` 输出一份许可证。年度按签发时间计 365 天；签名私钥不进入仓库和安装包。许可证未绑定付款服务，也未实现订单、退款或自动发货。应单独备份钥匙串中的许可与更新签名密钥。

## 构建和签名

`bash app/build.sh probe` 验证开发构建。`bash app/tools/build-universal.sh` 生成双架构 GUI 与两份独立 CLI；发布脚本拒绝单架构 GUI。Sparkle 2.10.0 通过固定 SHA-256 校验获取；核心与 CLI 不依赖 Sparkle。`ROOMY_BUILD_ARCH=arm64` 或 `x86_64` 指定架构。

正式 GUI 使用 `python3 app/tools/release-macos.py --help` 查看参数。脚本复制已验证构建，写入许可/更新公钥和 HTTPS 频道，从内部到外部签名，再提交公证、装订和 Gatekeeper 校验。指定 `--notary-profile` 才执行公证；未公证产物不得当作正式下载包。输出目录必须不存在，不覆盖旧版本。

发布前确认 `release-manifest.json` 的 `notarized` 为 true。将 DMG 和签名 `appcast.xml` 放到对应公开地址，再实际下载校验。发布新版本时必须递增 `CFBundleVersion`；自动检查由用户选择，Sparkle 自行处理签名校验和安装提示。

跨系统 CI、权限实机验证和 Mole 对照的结果以对应报告为准；生成工作流或安装包不代表已经通过。
