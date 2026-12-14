#!/bin/bash
# 本机安装 MoonRise.app 到 /Applications（LSUIElement 菜单栏 App）：
# 暂存组装（scripts/package-app.sh）→ 签名 → 校验 → 替换安装，任一步失败都不动已安装的 App。
set -euo pipefail
cd "$(dirname "$0")/.."

APP="/Applications/MoonRise.app"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

bash scripts/package-app.sh "$STAGE"
STAGED="$STAGE/MoonRise.app"

echo "==> 签名（优先级：Developer ID > MoonRiseSelfSign 自签 > ad-hoc）"
find_identity() {
  security find-identity -v -p codesigning 2>/dev/null \
    | grep -F "$1" | head -1 \
    | sed -E 's/^[^"]*"([^"]+)".*/\1/' || true
}
IDENT="$(find_identity 'Developer ID Application')"
[ -n "$IDENT" ] || IDENT="$(find_identity 'MoonRiseSelfSign')"
if [ -n "$IDENT" ]; then
  codesign --force --sign "$IDENT" --identifier com.rexzhang.moonrise "$STAGED"
  echo "✅ 已用签名身份：${IDENT}（TCC 授权跨重建稳定）"
else
  codesign --force --sign - --identifier com.rexzhang.moonrise "$STAGED"
  echo "⚠️ 未找到 MoonRiseSelfSign 证书：先运行 scripts/make-cert.sh 生成，"
  echo "   否则 TCC 权限会在每次重建后失效。本次已用 ad-hoc 签名。"
fi

echo "==> 校验暂存包"
codesign --verify --deep --strict "$STAGED"

echo "==> 安装到 $APP"
NEW="$APP.installing"
BACKUP="$APP.previous"
rm -rf "$NEW" "$BACKUP"
ditto "$STAGED" "$NEW"
codesign --verify --deep --strict "$NEW"
if [ -e "$APP" ]; then mv "$APP" "$BACKUP"; fi
if ! mv "$NEW" "$APP" || ! codesign --verify --deep --strict "$APP"; then
  rm -rf "$APP"
  if [ -e "$BACKUP" ]; then mv "$BACKUP" "$APP"; fi
  echo "❌ 替换安装失败，已恢复原 App" >&2
  exit 1
fi
rm -rf "$BACKUP"

echo "✅ 安装完成：$APP"
echo "   启动：open $APP"
