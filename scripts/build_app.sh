#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="AuraWall"
BUNDLE_ID="com.aurawall.macos"
OUT_APP="$ROOT_DIR/build/${APP_NAME}.app"

echo "==> [1/4] 生成高清深/浅色双套应用图标与浏览器插件图标..."
if [ ! -f "$ROOT_DIR/assets/AppIcon.icns" ] || [ ! -f "$ROOT_DIR/assets/AppIconLight.icns" ] || [ "$ROOT_DIR/scripts/generate_icons.swift" -nt "$ROOT_DIR/assets/AppIcon.icns" ] || [ "$ROOT_DIR/scripts/generate_icons.swift" -nt "$ROOT_DIR/assets/AppIconLight.icns" ]; then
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

if [ -f "$ROOT_DIR/assets/AppIconLight.icns" ]; then
    cp "$ROOT_DIR/assets/AppIconLight.icns" "$OUT_APP/Contents/Resources/AppIconLight.icns"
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

INSTALL_TO_APPLICATIONS="${INSTALL_TO_APPLICATIONS:-1}"
APPLICATIONS_APP="${APPLICATIONS_APP:-/Applications/${APP_NAME}.app}"

resolve_codesign_identity() {
    if [ -n "${CODESIGN_IDENTITY:-}" ]; then
        printf '%s\n' "${CODESIGN_IDENTITY}"
        return 0
    fi

    local identities
    identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if [ -z "$identities" ]; then
        printf '%s\n' "-"
        return 0
    fi

    local candidate sha1
    for candidate in "Aura Family Local Signer" "AuraWall Local Signer" "DiskLens Local Signer"; do
        sha1="$(printf '%s\n' "$identities" | grep -F "\"${candidate}\"" | grep -oE '[0-9A-Fa-f]{40}' | head -n 1 || true)"
        if [ -n "$sha1" ]; then
            printf '%s\n' "$sha1"
            return 0
        fi
    done

    for candidate in "Apple Development" "Developer ID Application"; do
        sha1="$(printf '%s\n' "$identities" | grep -F "\"${candidate}" | grep -oE '[0-9A-Fa-f]{40}' | head -n 1 || true)"
        if [ -n "$sha1" ]; then
            printf '%s\n' "$sha1"
            return 0
        fi
    done

    sha1="$(printf '%s\n' "$identities" | grep -E '[0-9A-Fa-f]{40}[[:space:]]+"' | grep -oE '[0-9A-Fa-f]{40}' | head -n 1 || true)"
    if [ -n "$sha1" ]; then
        printf '%s\n' "$sha1"
        return 0
    fi

    printf '%s\n' "-"
}

describe_codesign_identity() {
    local identity="$1"
    if [ "$identity" = "-" ]; then
        printf '%s\n' "Ad-hoc (-)"
        return 0
    fi

    local matched_name
    matched_name="$(security find-identity -v -p codesigning 2>/dev/null | grep -iF "$identity" | sed -nE 's/^[^"]*"([^"]+)".*$/\1/p' | head -n 1 || true)"
    if [ -n "$matched_name" ] && [ "$matched_name" != "$identity" ]; then
        printf '%s (%s)\n' "$matched_name" "$identity"
    else
        printf '%s\n' "$identity"
    fi
}

sign_and_verify_app() {
    local target_app="$1"
    local sign_identity="$2"
    codesign --force --deep --identifier "${BUNDLE_ID}" --sign "${sign_identity}" "$target_app"
    codesign --verify --deep --strict --verbose=2 "$target_app"
}

SIGN_IDENTITY="$(resolve_codesign_identity)"
SIGN_LABEL="$(describe_codesign_identity "$SIGN_IDENTITY")"

echo "==> [4/4] 执行代码签名与完整性校验 (${SIGN_LABEL})..."
if [ "$SIGN_IDENTITY" = "-" ]; then
    echo "💡 提示：当前未检测到持久化签名证书，已回退至 Ad-hoc 签名；可运行 ./scripts/setup_local_cert.sh 创建家族共享本地证书以免重编译后重复授予 TCC 权限。"
fi
sign_and_verify_app "$OUT_APP" "$SIGN_IDENTITY"

echo "✅ 构建完成！应用包位置: $OUT_APP"

if [ "$INSTALL_TO_APPLICATIONS" = "1" ]; then
    APPLICATIONS_DIR="$(dirname "$APPLICATIONS_APP")"
    if [ -d "$APPLICATIONS_APP" ] || [ -w "$APPLICATIONS_DIR" ]; then
        echo "==> 正在同步更新至 ${APPLICATIONS_APP}..."
        SYNCED=0
        if [ -w "$APPLICATIONS_DIR" ]; then
            rm -rf "$APPLICATIONS_APP"
            ditto "$OUT_APP" "$APPLICATIONS_APP"
            SYNCED=1
        elif [ -d "$APPLICATIONS_APP" ] && [ -w "$APPLICATIONS_APP" ]; then
            rsync -a --delete "$OUT_APP/" "$APPLICATIONS_APP/"
            SYNCED=1
        else
            echo "⚠️  跳过同步部署：当前用户对 ${APPLICATIONS_APP} 无写入权限。"
        fi

        if [ "$SYNCED" -eq 1 ]; then
            sign_and_verify_app "$APPLICATIONS_APP" "$SIGN_IDENTITY"
            echo "✅ 已同步部署并完成签名校验: $APPLICATIONS_APP"
        fi
    else
        echo "ℹ️  跳过 /Applications 同步部署（${APPLICATIONS_DIR} 不可写且 ${APPLICATIONS_APP} 不存在）。"
    fi
else
    echo "ℹ️  已跳过 /Applications 同步部署 (INSTALL_TO_APPLICATIONS=${INSTALL_TO_APPLICATIONS})。"
fi
