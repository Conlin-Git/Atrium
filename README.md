<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="Atrium">
</p>

<h1 align="center">Atrium</h1>

<p align="center">精选 Mac 工具，一处安装，统一更新。</p>

Atrium（中庭）是一个 macOS 工具集应用：在一个窗口里浏览、安装、更新和打开 Conlin 发布的工具。目前收录：

| 工具 | 说明 | 仓库 |
| --- | --- | --- |
| Twig | 原生 macOS Git 客户端 | [Conlin-Git/twig](https://github.com/Conlin-Git/twig) |
| MarkPeak | Markdown 阅读与编辑器 | [Conlin-Git/MarkPeak](https://github.com/Conlin-Git/MarkPeak) |
| SnipGo | 菜单栏截图与录屏 | [Conlin-Git/SnipGo](https://github.com/Conlin-Git/SnipGo) |
| BarFold | 菜单栏图标分组、收纳和聚合浮条 | [Conlin-Git/BarFold](https://github.com/Conlin-Git/BarFold) |
| Misaka | 互动桌宠、动作收藏和待办提醒 | [Conlin-Git/Misaka](https://github.com/Conlin-Git/Misaka) |

## 功能

- 每款工具一张卡片：本机安装版本、GitHub 最新版本、累计下载次数、安装包大小。
- **安装 / 更新 / 打开**：从工具仓库最新正式 Release 下载安装包（zip 优先，其次 dmg），校验包标识和签名后装到 `/Applications`。已安装的工具原位覆盖，装在 `~/Applications` 的也一样。更新正在运行的工具时，会先退出，装完再重新打开。
- **全部更新**：一次更新所有有新版本的工具。
- **下载计数**：安装包一律通过 Release 资源的 `browser_download_url` 下载，GitHub 会计入该资源的 `download_count`，在 Release 页面、API 和 Atrium 卡片上都能看到。计数可能延迟几分钟更新。
- **检查更新**：启动时每天自动检查一次 Atrium 自己的新版本，也可在「Atrium › 检查更新…」或窗口底部手动检查；下载 `Atrium-<版本>.zip`，校验后原位替换并重新打开。
- **新工具**：工具清单随 Atrium 打包，用户更新 Atrium 后就能看到新收录的工具，卡片上会标「新」。

Atrium 需要 macOS 14 或更高版本。SnipGo 需要 macOS 15 或更高版本。Misaka 和 BarFold 需要 Apple 芯片，BarFold 的菜单栏管理限 macOS 26。卡片显示不兼容原因，全部更新会跳过这些工具。

## 新增工具

前提：工具仓库是公开的，最新正式 Release 里有以应用名开头的 `.zip` 或 `.dmg`（zip 里或 dmg 根目录放 `.app`）。

```bash
# 1. 从本机装好的 .app 和 GitHub 仓库生成清单条目，并导出图标到 Resources/ToolIcons
./scripts/add-tool.sh /Applications/Swayframe.app Conlin-Git/Swayframe \
    --tagline "动态桌面壁纸" --summary "本地视频、二次元和天文素材做动态桌面，支持屏幕保护程序。" --category 桌面

# 2. 修改 Resources/Info.plist 的 CFBundleShortVersionString，提交并推送

# 3. 发布新版本，用户「检查更新」后就能看到并安装新工具
./scripts/release.sh publish
```

`add-tool.sh` 会读取 `.app` 的包标识、应用名、最低系统版本和图标，检查仓库最新 Release 有可用安装包，再写入 `Resources/tools.json`；同一个 id 再跑一次就是更新条目。也可以直接编辑 `tools.json`，字段含义见 `Sources/Atrium/Catalog.swift`。

## 构建与发布

```bash
./scripts/build.sh            # 生成 .build/app.noindex/Atrium.app
./scripts/build.sh --install  # 安装到 /Applications 并向系统注册
swift scripts/make-icon.swift Resources/AppIcon.icns  # 重新生成图标
./scripts/release.sh package  # 本地打包并验签
```

检查更新读取 Info.plist 的 `AtriumUpdateRepository`（默认 `Conlin-Git/Atrium`）。每次发布上传 `Atrium-<版本>.zip`（应用内更新用）和 `Atrium.dmg`（手动下载用，最新版链接固定为 `https://github.com/Conlin-Git/Atrium/releases/latest/download/Atrium.dmg`）。

新版安装包使用固定品牌自签证书，没有经过 Apple 公证。第一次打开下载的 Atrium 时，如果系统提示无法验证开发者，请在「系统设置 › 隐私与安全性」中点「仍要打开」。由 Atrium 下载安装的工具不带隔离属性，可以直接打开。

安装 SnipGo、MarkPeak、Twig 时，先校验 .sig 附件，再核对各自的固定证书。

BarFold 和 Misaka 从同一版本的 GitHub Release 读取 appcast.xml。Atrium 只选与标签相符的完整 ZIP，使用每款工具独立的公钥核验归档，再检查代码签名、应用标识、版本号和构建号。BarFold 同时验证清单签名。从 1.2.8 及之前的旧版 BarFold 首次升级时，经过旧证书验证后可以切换到专属证书，macOS 可能要求重新授权辅助功能和屏幕录制。

## 签名与发版

构建正式应用需要本项目的品牌证书和私钥。签名指纹、仓库与产物路径见 [release.conf](scripts/release.conf)。证书缺失时构建停止。请保留 Bundle ID 和签名身份，避免影响已有系统授权。自签名无法替代 Apple 公证。

请把 Sparkle 的 `generate_keys` 和 `sign_update` 放在 `~/Library/Developer/Sparkle/bin`，或设置 `SPARKLE_BIN`。脚本使用钥匙串中的更新密钥，为每个安装包生成同名 `.sig`。应用内下载会在使用安装包前验证 Ed25519 签名。发布前递增版本号和构建号。

```bash
./scripts/release.sh package   # 只在本地构建、打包并验签
./scripts/release.sh verify    # 复验本地产物
./scripts/release.sh publish   # 提交并推送后，重新打包并创建 GitHub Release
```
