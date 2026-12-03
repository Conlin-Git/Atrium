#!/bin/bash
# 往 Atrium 工具清单里新增（或更新）一款工具：
#   ./scripts/add-tool.sh <应用路径.app> <GitHub 仓库 owner/name> [选项]
# 选项：
#   --tagline "一句话定位"     默认取 GitHub 仓库的 description
#   --summary "两三句功能介绍"  默认同 tagline
#   --category "分类"          默认「工具」
#   --prefix "安装包名前缀"     默认取应用名，用来在 Release 资源里挑 zip / dmg
# 从 .app 读取包标识、应用名、最低系统版本和图标；检查仓库最新 Release 里有可安装的 zip 或 dmg。
# 加完后：改 Info.plist 版本号 → 提交推送 → ./scripts/release.sh，用户更新 Atrium 就能看到新工具。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
[ $# -ge 2 ] || usage 2

APP="${1%/}"; REPO="$2"; shift 2
TAGLINE=""; SUMMARY=""; CATEGORY="工具"; PREFIX=""
while [ $# -gt 0 ]; do
    case "$1" in
        --tagline) TAGLINE="$2"; shift 2 ;;
        --summary) SUMMARY="$2"; shift 2 ;;
        --category) CATEGORY="$2"; shift 2 ;;
        --prefix) PREFIX="$2"; shift 2 ;;
        -h|--help) usage ;;
        *) echo "未知参数：$1" >&2; usage 2 ;;
    esac
done

PLIST="$APP/Contents/Info.plist"
[ -f "$PLIST" ] || { echo "找不到 $PLIST" >&2; exit 1; }
read_plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true; }
BUNDLE_ID=$(read_plist CFBundleIdentifier)
APP_NAME=$(basename "$APP" .app)
NAME=$(read_plist CFBundleDisplayName); [ -n "$NAME" ] || NAME=$(read_plist CFBundleName); [ -n "$NAME" ] || NAME="$APP_NAME"
MIN_OS=$(read_plist LSMinimumSystemVersion); [ -n "$MIN_OS" ] || MIN_OS="14.0"
[ -n "$PREFIX" ] || PREFIX="$APP_NAME"
[ -n "$BUNDLE_ID" ] || { echo "$APP 没有 CFBundleIdentifier。" >&2; exit 1; }

# 仓库必须公开，且最新 Release 有安装包（下载走 browser_download_url，才会计入下载次数）
REPO_JSON=$(gh api "repos/$REPO") || { echo "读取仓库 $REPO 失败。" >&2; exit 1; }
[ "$(echo "$REPO_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["private"])')" = "False" ] \
    || { echo "$REPO 是私有仓库，用户无法下载。" >&2; exit 1; }
[ -n "$TAGLINE" ] || TAGLINE=$(echo "$REPO_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("description") or "")')
[ -n "$TAGLINE" ] || { echo "仓库没有 description，请用 --tagline 指定。" >&2; exit 1; }
[ -n "$SUMMARY" ] || SUMMARY="$TAGLINE"
ASSET=$(gh api "repos/$REPO/releases/latest" --jq ".assets[].name" 2>/dev/null \
    | python3 -c 'import sys; p=sys.argv[1].lower(); n=[l.strip() for l in sys.stdin if l.lower().startswith(p)]; z=[x for x in n if x.lower().endswith(".zip")]; d=[x for x in n if x.lower().endswith(".dmg")]; print((z or d or [""])[0])' "$PREFIX")
[ -n "$ASSET" ] || { echo "$REPO 的最新 Release 里没有以 $PREFIX 开头的 zip 或 dmg。" >&2; exit 1; }

ID=$(echo "$APP_NAME" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9\n' '-')

# 图标：取 .app 的 icns 导出 256px png
ICON_FILE=$(read_plist CFBundleIconFile); [ -n "$ICON_FILE" ] || ICON_FILE="AppIcon"
ICNS="$APP/Contents/Resources/${ICON_FILE%.icns}.icns"
if [ -f "$ICNS" ]; then
    sips -s format png -Z 256 "$ICNS" --out "$ROOT/Resources/ToolIcons/$ID.png" >/dev/null
    ICON="$ID"
else
    echo "提示：没找到 $ICNS，卡片会在未安装时显示占位图标。" >&2
    ICON=""
fi

T_ID="$ID" T_NAME="$NAME" T_TAGLINE="$TAGLINE" T_SUMMARY="$SUMMARY" T_CATEGORY="$CATEGORY" T_REPO="$REPO" \
T_BUNDLE="$BUNDLE_ID" T_APP="$APP_NAME" T_PREFIX="$PREFIX" T_MIN="$MIN_OS" T_ICON="$ICON" T_ASSET="$ASSET" \
python3 - "$ROOT/Resources/tools.json" <<'EOF'
import json, os, sys
e = os.environ
path = sys.argv[1]
tools = json.load(open(path, encoding="utf-8"))
entry = {
    "id": e["T_ID"], "name": e["T_NAME"], "tagline": e["T_TAGLINE"], "summary": e["T_SUMMARY"],
    "category": e["T_CATEGORY"], "repository": e["T_REPO"], "bundleIdentifier": e["T_BUNDLE"],
    "appName": e["T_APP"], "assetPrefix": e["T_PREFIX"], "minimumSystem": e["T_MIN"],
}
if e["T_ICON"]:
    entry["icon"] = e["T_ICON"]
index = next((i for i, t in enumerate(tools) if t["id"] == entry["id"]), None)
if index is None:
    tools.append(entry); action = "已新增"
else:
    tools[index] = entry; action = "已更新"
with open(path, "w", encoding="utf-8") as f:
    json.dump(tools, f, ensure_ascii=False, indent=2)
    f.write("\n")
print(f"{action} {entry['name']}（{entry['bundleIdentifier']}），安装包 {e['T_ASSET']}")
EOF
echo "下一步：修改 Resources/Info.plist 的版本号 → 提交推送 → ./scripts/release.sh"
