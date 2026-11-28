# 构建与贡献 · Contributing

## 在本机运行

在 macOS 上安装包含 Swift 6 和 Swift Testing 的 Xcode 或 Command Line Tools。本项目使用 Swift Package Manager，运行时依赖 AppKit、SwiftUI、ApplicationServices 等系统框架。以下命令在仓库根目录运行。

```sh
./scripts/test.sh
./scripts/build-app.sh
open ".build/轻屏.app"
```

开发版默认使用本地临时签名。使用已有的代码签名身份时，打包前设置 `LIGHTSCREEN_SIGN_IDENTITY`。项目沿用早期版本的 bundle ID `local.anthony.light-screen`，工作区保存在 `~/Library/Application Support/LightScreen/state.json`。更换临时签名后可能需要重新授权。

## 验证窗口行为

单元测试通过模拟窗口系统验证布局、工作区持久化、权限变化及屏幕切换。要检查真实显示器上的坐标和大小，可对**安装在应用程序里的副本**运行下列命令。第一条返回该进程的实际授权状态。第二条创建临时测试窗口，在每台已连接的显示器上移动、缩放并回读；测试结束后会关闭该窗口。

```sh
./scripts/window-smoke.sh --diagnose "/Applications/轻屏.app"
./scripts/window-smoke.sh "/Applications/轻屏.app"
```

报告布局问题时，请说明 macOS 版本、屏幕数量与方向、窗口属于哪个应用，以及切屏前后的预期与实际位置。简图或虚构的工作区名称通常就足够。提交修改时说明复测过哪些屏幕组合。[问题反馈](https://github.com/AnthonyChenny/light-screen/issues) · [私下报告安全问题](SECURITY.md)

## For contributors

Use Xcode or Command Line Tools with Swift 6 and Swift Testing on macOS. Run the three commands above to test, build and open the menu bar app. The package uses macOS frameworks. By default the bundle is ad-hoc signed. Set `LIGHTSCREEN_SIGN_IDENTITY` before building to use an existing signing identity.

Run the two diagnostics against the copy you actually installed. The first checks that app’s permission. The second creates a temporary window, checks its geometry on each connected display and closes it. In an issue or PR, describe the macOS version, connected displays, app and expected geometry, plus any setups you tested. A sketch using sample data is welcome. [Release packaging](docs/RELEASING.md) · [License](LICENSE)
