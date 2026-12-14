#!/bin/bash
# 组装 MoonRise.app 到指定暂存目录（只组装，不签名、不写入 /Applications）。
# 本地安装与 GitHub Actions 发布共用本脚本；版本号与构建号单一来源 = assets/Info.plist。
#
# 用法：
#   bash scripts/package-app.sh <输出目录> [--universal]
# 输出：<输出目录>/MoonRise.app
set -euo pipefail
cd "$(dirname "$0")/.."

OUT_DIR="${1:?用法: package-app.sh <输出目录> [--universal]}"
MODE="${2:-native}"
APP="$OUT_DIR/MoonRise.app"
PLIST="assets/Info.plist"

ARCH_FLAGS=""
if [ "$MODE" = "--universal" ]; then
  ARCH_FLAGS="--arch arm64 --arch x86_64"
elif [ "$MODE" != "native" ]; then
  echo "❌ 未知构建模式：${MODE}（可选 native / --universal）"
  exit 2
fi

plutil -lint "$PLIST" >/dev/null

# --show-bin-path 只解析路径不构建；先取路径再展示并执行真正的构建
BIN_DIR="$(swift build -c release $ARCH_FLAGS --show-bin-path)"
echo "==> swift build -c release ${ARCH_FLAGS}"
swift build -c release $ARCH_FLAGS
BIN="$BIN_DIR/MoonRiseBar"
[ -x "$BIN" ] || { echo "❌ 构建产物不存在：$BIN"; exit 1; }

if [ "$MODE" = "--universal" ]; then
  ARCHS="$(lipo -archs "$BIN")"
  echo "==> Universal 架构：$ARCHS"
  case "$ARCHS" in *arm64*) ;; *) echo "❌ 缺少 arm64 架构"; exit 1 ;; esac
  case "$ARCHS" in *x86_64*) ;; *) echo "❌ 缺少 x86_64 架构"; exit 1 ;; esac
fi

echo "==> 组装 $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MoonRise"
cp "$PLIST" "$APP/Contents/Info.plist"

echo "==> 编译 App 图标（assets/brand/MoonRise.iconset → .icns）"
iconutil -c icns assets/brand/MoonRise.iconset -o "$APP/Contents/Resources/MoonRise.icns"

# macOS 26+ 新格式：若 IconComposer 导出的 .icon 存在则一并装入（系统优先使用，无系统托盘白圈）
if [ -f assets/brand/MoonRise.icon ]; then
  cp assets/brand/MoonRise.icon "$APP/Contents/Resources/MoonRise.icon"
fi

echo "✅ 已组装：$APP"
