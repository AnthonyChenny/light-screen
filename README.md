# 轻屏 · Light Screen

**中文** · [English](README.en.md)

轻屏是一个 macOS 菜单栏窗口整理工具。在工位摆好编辑器、浏览器和聊天窗口，存为「双屏开发」。拔掉外接屏去开会时，轻屏可以切到你为笔记本保存的「单屏会议」。回到工位接上显示器，原来的布局也能跟着回来。

[下载轻屏 0.1.0（Apple Silicon）](https://github.com/AnthonyChenny/light-screen/releases/download/v0.1.0/light-screen-0.1.0-arm64.dmg) · [安装与卸载](docs/INSTALL.zh-CN.md) · [构建与贡献](CONTRIBUTING.md) · [更新记录](CHANGELOG.md)

<img src="docs/screenshots/panel.png" width="310" alt="轻屏菜单栏面板，当前显示器上有三个平铺位置"> <img src="docs/screenshots/workspaces.png" width="310" alt="工作区列表，可以在双屏开发、三屏办公和单屏会议之间切换">

上图使用示例窗口和工作区渲染自轻屏的实际界面。当前操作界面为简体中文。

## 安装

当前安装包面向 **Apple Silicon（M 系列），macOS 14 或更高版本**。0.1.0 在 macOS 27.0.1 上构建和验证，采用本地临时签名，尚未经过 Apple 公证。

1. 点击上方下载链接，或在发布页的 **Assets** 中选择 `light-screen-0.1.0-arm64.dmg`。[0.1.0 发布页](https://github.com/AnthonyChenny/light-screen/releases/tag/v0.1.0)
2. 双击 DMG，把 **轻屏** 拖到同一窗口的 **Applications** 文件夹。复制完成后推出磁盘映像，从 **访达 → 应用程序 → 轻屏** 启动。
3. 点击菜单栏的分栏图标，选择 **前往授权**。允许轻屏调整窗口后，返回面板点 **重新检查**。添加应用时可按 **⇧⌘G** 输入 `/Applications/轻屏.app`。

首次打开遇到 macOS 安全提示，或系统设置里的开关已开启但应用仍在等授权，可以按安装指南核对应用路径和版本。[安装与权限排查](docs/INSTALL.zh-CN.md)

## 窗口怎么摆

| 我想做什么 | 在轻屏里怎么做 |
| --- | --- |
| 开关窗口时自动补位 | 开启「自动平铺」，给当前屏幕选网格、分栏、分行或主次布局，每屏可指定 1–4 个平铺位置。 |
| 记住刚刚拖好的大小和位置 | 开启「记住位置」。重开窗口时会尝试恢复当前屏幕组合下最近手调的位置。 |
| 回到一套固定布局 | 在「工作区」保存当前布局，之后可从菜单或用自定义全局快捷键恢复。要覆盖保存版，选择「用当前布局更新」。 |
| 切换三屏、双屏和笔记本 | 分别连接每种组合，各保存一套默认工作区，再开启「跟随显示器切换」。同样是双屏，也可以按连接的是哪两块屏分别匹配。 |
| 保持某个应用自由摆放 | 在面板关闭「将该应用纳入平铺」。工作区里也可以逐个选择切换时自动启动哪些应用。 |

首次启动时，「记住位置」已开启，「自动平铺」和「跟随显示器切换」默认关闭。每种屏幕组合保存的第一套工作区会成为默认项，之后可以在工作区的 **…** 菜单里更改。

## 窗口范围与隐私

轻屏整理当前桌面上可以移动、缩放的普通窗口。恢复工作区时，额外打开的窗口会保留。同一应用的多个文档关闭再打开后，可能互换位置。全屏、最小化、固定尺寸的窗口会跳过。遇到外观相同且系统难以区分的显示器，可在设置里手动辨认。

布局、应用标识、工作区名称与窗口位置存放在本机的 `~/Library/Application Support/LightScreen/state.json`。窗口匹配使用应用和几何信息，轻屏不记录文档标题，也不上传布局。整理窗口需要 macOS 的窗口控制权限。

## 开发与许可

```sh
./scripts/test.sh
./scripts/build-app.sh
./scripts/build-dmg.sh
```

打包后在 `dist/0.1.0/` 可以找到 DMG 和对应的 SHA-256 校验文件。项目采用 MIT 许可证。菜单栏面板的交互参考了 Shoji。[MIT 许可证](LICENSE) · [Shoji](https://shojimac.com/) · [发布指南](docs/RELEASING.md) · [反馈问题](https://github.com/AnthonyChenny/light-screen/issues)
