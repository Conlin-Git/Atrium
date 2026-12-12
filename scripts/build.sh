#!/bin/bash
# 构建 Atrium.app：./scripts/build.sh [--install]
#   产物在 .build/app.noindex/Atrium.app（.noindex 目录不进 Spotlight）；
#   --install 复制到 /Applications 并向系统注册。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/.build/app.noindex/Atrium.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
INSTALL=false
for arg in "$@"; do
    case "$arg" in
        --install) INSTALL=true ;;
        -h|--help) echo "用法：./scripts/build.sh [--install]"; exit 0 ;;
        *) echo "未知参数：$arg" >&2; exit 2 ;;
    esac
done

if $INSTALL && pgrep -xq Atrium; then
    echo "Atrium 正在运行，请先退出后再安装。" >&2
    exit 1
fi

cd "$ROOT"
# 校验工具清单，避免带着坏掉的 JSON 发版
/usr/bin/plutil -lint -s Resources/Info.plist
python3 -c 'import json,sys; t=json.load(open("Resources/tools.json")); ids=[x["id"] for x in t]; assert len(ids)==len(set(ids)), "工具 id 重复"' \
    || { echo "Resources/tools.json 无效。" >&2; exit 1; }
[ -f Resources/AppIcon.icns ] || swift scripts/make-icon.swift Resources/AppIcon.icns
swift build -c release --product Atrium
BIN="$(swift build -c release --show-bin-path)/Atrium"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Atrium"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/tools.json "$APP/Contents/Resources/"
cp -R Resources/ToolIcons "$APP/Contents/Resources/ToolIcons"
printf 'APPL????' > "$APP/Contents/PkgInfo"
# 去掉 SwiftPM 调试映射中的绝对路径，保留 .build 下的原始二进制。
/usr/bin/strip -S "$APP/Contents/MacOS/Atrium"
# 固定品牌证书的公开指纹。缺少对应私钥时停止构建。
source scripts/release.conf
codesign --force --sign "$identity" "$APP" >/dev/null
codesign --verify --deep --strict "$APP"
echo "已生成 $APP"

if $INSTALL; then
    DEST="/Applications/Atrium.app"
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    "$LSREGISTER" -f "$DEST"
    "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
    rm -rf "$APP"
    echo "已安装到 $DEST"
fi
