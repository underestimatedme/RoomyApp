# Roomy 源码许可

Roomy 自有的直接下载版 macOS 图形应用（原生宿主、网页界面、更新及激活代码）、Mac App Store 目标、共享扫描核心、完整 CLI，以及配套的自有构建脚本、测试、生成样本和产品文档，均采用 GNU General Public License 第 3 版（仅限此版本，`GPL-3.0-only`）。完整条款见 [LICENSE](../LICENSE) 和 [LICENSES/GPL-3.0-only.txt](../LICENSES/GPL-3.0-only.txt)。

第三方代码、素材和引文保留各自的版权、署名和许可条款。完整产品源码中的 `LICENSES/D3.txt` 收录了网页界面随附的 D3 7.9.0 及其组件的许可。直接下载版的构建脚本会将 Sparkle 自带的许可证复制到应用包的 `Contents/Resources/Licenses/Sparkle.txt`。Roomy 的名称、标志和其他商标权由各权利人保留。此前已按 MPL-2.0 授权的副本继续适用当时的授权。

## 构建与分发

直接下载版使用 `bash app/build.sh` 构建。Mac App Store 目标使用 `bash app/store/build.sh`。官方完整 CLI 免费，可离线运行，无需购买或激活图形应用。图形产品的价格、支付及试用安排与源码许可分开。

运行 `bash app/tools/build-cli.sh` 后，使用 `python3 app/tools/package-cli.py --output app/build/cli-release` 生成当前架构的 CLI、与其匹配的源码包和 SHA-256 校验清单。输出目录必须是新目录。开发包采用 ad-hoc 签名。分发二进制时，请按照 GPL 第 6 节提供该构建对应的完整源码，并保留适用的第三方声明。GUI 的对应源码包括其界面与构建脚本，独立 CLI 源码包仅用于 CLI。
