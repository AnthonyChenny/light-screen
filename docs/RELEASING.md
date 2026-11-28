# 构建 DMG 与准备 GitHub Release

[贡献指南](../CONTRIBUTING.md) · [更新记录](../CHANGELOG.md) · [English summary](#release-from-a-checkout)

## 在本机打包

```sh
./scripts/test.sh
./scripts/build-dmg.sh
(cd dist/0.1.0 && shasum -a 256 -c light-screen-0.1.0-arm64.dmg.sha256)
```

打包脚本从本次构建的 Info.plist 和可执行文件读取版本与架构，在空目录组装应用，将 MIT 许可放进应用资源。镜像包含轻屏和指向系统 `/Applications` 的拖放入口。生成压缩只读 DMG 后，脚本会验证镜像，挂载检查签名、可执行文件和拖放目标，最后计算 SHA-256。构建产物保存在 `dist/<版本>/`。以上文件名对应 0.1.0 的 Apple Silicon 构建。

## 发布到 GitHub

1. 选定本次发布对应的源码提交和版本标签，例如 `v0.1.0`。改版本时，同步更新构建脚本生成的 `CFBundleShortVersionString`、构建号、文档和更新记录。
2. 在 GitHub Releases 新建草稿，选择对应标签，附上这次构建的 DMG。使用下方发布说明，补入这份 DMG 旁边的 `.sha256` 文件中的实际摘要。
3. 核对文件名、芯片、最低系统版本、签名状态及下载入口后发布。普通用户下载 DMG；GitHub 按标签提供的源码归档供开发者使用。[GitHub Releases 文档](https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository)

### 0.1.0 发布说明

轻屏可以为笔记本、双屏和三屏分别保存工作区，在连接或拔下显示器时恢复布局，也能记住窗口最近手调的位置。请下载 `light-screen-0.1.0-arm64.dmg`，打开后将轻屏拖入 Applications，再从「应用程序」启动。需要 Apple Silicon、macOS 14 或更高版本。此构建使用本地临时签名，尚未经过 Apple 公证。[中文安装指南](INSTALL.zh-CN.md)

Light Screen restores saved workspaces as displays connect or disconnect, and remembers your last manual window adjustments. Open the DMG, drag the app onto Applications, then launch it from there. Requires Apple Silicon and macOS 14 or later. The 0.1.0 build is ad-hoc signed and has not been notarized by Apple. [English installation guide](INSTALL.en.md)

**SHA-256 · 0.1.0 arm64 DMG**

```text
7ab7c40bf8488b82ece24d57f93b73c2a77778f6ae836c3ab7ca79c9fcd0b1fa  light-screen-0.1.0-arm64.dmg
```

## Release from a checkout

Run the commands above using the source revision you plan to tag. The packaging script creates and verifies the compressed DMG and writes a SHA-256 file beside it. Attach the DMG to a GitHub release draft for the matching tag and paste the checksum of that exact file into the release notes.
