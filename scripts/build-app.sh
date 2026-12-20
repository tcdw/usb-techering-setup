#!/usr/bin/env bash
# 用 Xcode 工程构建 build/USB Tethering.app
# 用法：scripts/build-app.sh [--debug] [--open]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=Release
OPEN=0
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG=Debug ;;
    --open) OPEN=1 ;;
    *) echo "未知参数: $arg" >&2; exit 1 ;;
  esac
done

# Command Line Tools 的 SDK 缺失或损坏时，改用 Xcode 自带的工具链
if ! xcrun --show-sdk-version >/dev/null 2>&1 && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

if [ ! -f USBTethering/AppIcon.icns ]; then
  swift scripts/make-icon.swift USBTethering
fi

xcodebuild \
  -project USBTethering.xcodeproj \
  -scheme USBTethering \
  -configuration "$CONFIG" \
  -destination "generic/platform=macOS" \
  -derivedDataPath build/DerivedData \
  -quiet \
  build

APP="build/USB Tethering.app"
rm -rf "$APP"
ditto "build/DerivedData/Build/Products/$CONFIG/USB Tethering.app" "$APP"
echo "✅ 已生成 $APP"

if [ "$OPEN" = 1 ]; then
  open "$APP"
fi
