#!/bin/bash
# 构建 Roomy.app。不需要 Xcode 工程，只要 Command Line Tools。
#   ./build.sh          构建 app
#   ./build.sh run      构建并运行
#   ./build.sh probe    构建并做一次不弹窗的启动自检（桥往返）
#   ./build.sh cli      只构建完整免费命令行 build/roomy
set -euo pipefail
cd "$(dirname "$0")"

build_cli() {
  bash tools/build-cli.sh
}

if [ "${1:-}" = "cli" ]; then
  build_cli
  exit 0
fi

APP_NAME=$(/usr/libexec/PlistBuddy -c "Print :CFBundleName" Info.plist)
OUT="build/${APP_NAME}.app"
CONTENTS="$OUT/Contents"
BUILD_ARCH="${ROOMY_BUILD_ARCH:-$(uname -m)}"
case "$BUILD_ARCH" in arm64|x86_64) ;; *) echo "Unsupported architecture: $BUILD_ARCH" >&2; exit 2 ;; esac
SCANNER_SRC=$(find Sources/Scanner -name '*.swift' | sort)

# 签名身份：ad-hoc 签名按每次构建的哈希认 app，重编一次完全磁盘访问等授权就失效。
# 钥匙串里有 Apple Development 证书就用它（系统按 bundle id + 证书认，重编授权还在），没有退回 ad-hoc。
# ROOMY_SIGN_IDENTITY 可指定身份，设成 - 强制 ad-hoc
SIGN_IDENTITY="${ROOMY_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development: /{print $2; exit}')}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [ "$SIGN_IDENTITY" = "-" ]; then SIGN_LABEL="ad-hoc"
else SIGN_LABEL=$(security find-identity -v -p codesigning 2>/dev/null | awk -v id="$SIGN_IDENTITY" '$2 == id {sub(/^[^"]*"/, ""); sub(/"$/, ""); print; exit}'); SIGN_LABEL="${SIGN_LABEL:-$SIGN_IDENTITY}"; fi

echo "▸ 图标"
bash tools/build-icon.sh

if [ -f web/index.html ]; then
  echo "▸ 界面：web/index.html（空间地形）"
  mkdir -p Resources && cp web/index.html Resources/index.html
else
  echo "▸ 从原型生成界面（全景图）"
  python3 tools/build-index.py
fi

rm -rf "$OUT"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources/web"

echo "▸ 更新框架"
bash tools/fetch-sparkle.sh
mkdir -p "$CONTENTS/Frameworks"
ditto build/vendor/Sparkle-2.10.0/Sparkle.framework "$CONTENTS/Frameworks/Sparkle.framework"

echo "▸ 编译 Swift"
# shellcheck disable=SC2086
swiftc -O -whole-module-optimization -framework AppKit -framework WebKit -framework CoreServices -framework CryptoKit -framework ServiceManagement -framework UserNotifications \
  -target "$BUILD_ARCH-apple-macos14.0" -F build/vendor/Sparkle-2.10.0 -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  Sources/main.swift Sources/ReleaseServices.swift Sources/Handlers.swift Sources/AutomationHandlers.swift Sources/AutomationService.swift Sources/CleanupReviewExport.swift Sources/MaintenanceHandlers.swift Sources/GUILicense.swift Sources/RoomyUpdater.swift Sources/SecurityPolicy.swift $SCANNER_SRC -o "$CONTENTS/MacOS/$APP_NAME"

echo "▸ 后台调度程序"
SCHEDULER="$CONTENTS/Library/RoomyScheduler.app"
mkdir -p "$SCHEDULER/Contents/MacOS" "$CONTENTS/Library/LaunchAgents"
cp scheduler/Info.plist "$SCHEDULER/Contents/Info.plist"
cp scheduler/com.atlaspaces.roomy.scheduler.plist "$CONTENTS/Library/LaunchAgents/"
swiftc -O -whole-module-optimization -framework AppKit -framework CoreServices -framework CryptoKit -framework Security -framework ServiceManagement -framework UserNotifications \
  -target "$BUILD_ARCH-apple-macos14.0" scheduler/main.swift Sources/AutomationService.swift Sources/GUILicense.swift $SCANNER_SRC -o "$SCHEDULER/Contents/MacOS/RoomyScheduler"
codesign --force --sign "$SIGN_IDENTITY" "$SCHEDULER"

echo "▸ 拷资源"
cp Info.plist "$CONTENTS/Info.plist"
cp Resources/AppIcon.icns "$CONTENTS/Resources/"
cp Resources/index.html "$CONTENTS/Resources/web/index.html"
cp web/*.css "$CONTENTS/Resources/web/"
cp web/app-icon.png "$CONTENTS/Resources/web/"
cp web/*.js "$CONTENTS/Resources/web/" 2>/dev/null || true   # d3 打进包里，沙盒 app 不联网
mkdir -p "$CONTENTS/Resources/Licenses"
cp build/vendor/Sparkle-2.10.0/LICENSE "$CONTENTS/Resources/Licenses/Sparkle.txt"
cp ../LICENSES/{GPL-3.0-only,MPL-2.0,D3}.txt "$CONTENTS/Resources/Licenses/"
cp ../LICENSE "$CONTENTS/Resources/Licenses/Roomy-NOTICE.txt"
cp ../docs/licensing.md "$CONTENTS/Resources/Licenses/Source-Boundaries.md"
cp web/space-map.html "$CONTENTS/Resources/web/"
cp web/*.svg "$CONTENTS/Resources/web/"
cp Resources/Roomy.icns "$CONTENTS/Resources/"

echo "▸ 命令行工具"
bash tools/build-public-cli.sh "$CONTENTS"

echo "▸ 签名（${SIGN_LABEL}）"
codesign --force --sign "$SIGN_IDENTITY" --entitlements app.entitlements "$OUT" 2>/dev/null || codesign --force --sign "$SIGN_IDENTITY" "$OUT"

echo "✓ $OUT  ($(du -sh "$OUT" | cut -f1))"

case "${1:-}" in
  run)   open "$OUT" ;;
  probe) "$CONTENTS/MacOS/$APP_NAME" --probe ;;
esac
