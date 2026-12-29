#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="AuraWall"
BUNDLE_ID="com.aurawall.macos"
OUT_APP="$ROOT_DIR/build/${APP_NAME}.app"

echo "==> [1/4] 生成高清应用图标与浏览器插件图标..."
if [ ! -f "$ROOT_DIR/assets/AppIcon.icns" ] || [ "$ROOT_DIR/scripts/generate_icons.swift" -nt "$ROOT_DIR/assets/AppIcon.icns" ]; then
    swift "$ROOT_DIR/scripts/generate_icons.swift"
fi

echo "==> [2/4] 使用 Release 全量优化模式编译 ${APP_NAME}..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [ ! -f "$BIN_PATH" ]; then
    echo "错误：未找到编译产物 $BIN_PATH"
    exit 1
fi

echo "==> [3/4] 组装标准 macOS 应用包 ${OUT_APP}..."
rm -rf "$OUT_APP"
mkdir -p "$OUT_APP/Contents/MacOS"
mkdir -p "$OUT_APP/Contents/Resources"

cp "$BIN_PATH" "$OUT_APP/Contents/MacOS/${APP_NAME}"
chmod +x "$OUT_APP/Contents/MacOS/${APP_NAME}"

if [ -f "$ROOT_DIR/assets/AppIcon.icns" ]; then
    cp "$ROOT_DIR/assets/AppIcon.icns" "$OUT_APP/Contents/Resources/AppIcon.icns"
fi

if [ -d "$ROOT_DIR/extension" ]; then
    cp -R "$ROOT_DIR/extension" "$OUT_APP/Contents/Resources/BrowserExtension"
fi

cat << EOF > "$OUT_APP/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>AuraWall</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSMultipleInstancesProhibited</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSLocationUsageDescription</key>
    <string>AuraWall 需要获取您当前所在的城市位置，以便自动感知实时天气并智能切换契合晴雨雪氛围的桌面壁纸。位置仅用于城市级天气查询，绝不记录或上传轨迹。</string>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>AuraWall 需要获取您当前所在的城市位置，以便自动感知实时天气并智能切换契合晴雨雪氛围的桌面壁纸。位置仅用于城市级天气查询，绝不记录或上传轨迹。</string>
</dict>
</plist>
EOF

echo "==> [4/4] 执行 Ad-hoc 本地代码签名..."
codesign --force --deep --identifier "${BUNDLE_ID}" --sign - "$OUT_APP"

echo "✅ 构建完成！应用包位置: $OUT_APP"
