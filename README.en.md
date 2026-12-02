# Light Screen · 轻屏

[中文](README.md) · **English**

Light Screen is a macOS menu bar window manager. Save your editor, browser and chat windows as a two-display workspace at your desk. When you unplug the displays for a meeting, Light Screen can restore a different layout for the laptop. Reconnect them to return to your desk layout.

[Download Light Screen 0.1.0 for Apple Silicon](https://github.com/AnthonyChenny/light-screen/releases/download/v0.1.0/light-screen-0.1.0-arm64.dmg) · [Installation and removal](docs/INSTALL.en.md) · [Build and contribute](CONTRIBUTING.md) · [Changelog](CHANGELOG.md)

<img src="docs/screenshots/panel.png" width="310" alt="Light Screen’s menu bar panel with three tile positions on the selected display"> <img src="docs/screenshots/workspaces.png" width="310" alt="Saved workspaces for two displays, three displays and laptop meetings">

The images show the application's own views rendered with sample windows and workspaces. The current interface is in Simplified Chinese.

## Installation

The 0.1.0 disk image targets **Apple Silicon and macOS 14 or later**. It was built and checked on macOS 27.0.1. This build uses an ad-hoc signature and has not been notarized by Apple.

1. Use the download link above or select `light-screen-0.1.0-arm64.dmg` under **Assets** on the release page. [Release 0.1.0](https://github.com/AnthonyChenny/light-screen/releases/tag/v0.1.0)
2. Open the DMG. Drag **轻屏** (Light Screen) onto **Applications** in the same window. Eject the image after the copy finishes, then launch the app from **Finder → Applications**.
3. Click the split-window icon in the menu bar. Select **前往授权** to open System Settings, grant window control, then click **重新检查** to recheck. In the file chooser, press **⇧⌘G** and enter `/Applications/轻屏.app` to select the installed copy.

The installation guide explains first-launch alerts, the names of the macOS permission panes and how to replace an old permission entry. [Installation and troubleshooting](docs/INSTALL.en.md)

## Using Light Screen

| What you want | How to set it up |
| --- | --- |
| Rearrange windows as they open and close | Turn on **自动平铺**. Pick a grid, columns, rows or a main-and-side layout with 1–4 tile positions per display. |
| Remember your last manual adjustment | Keep **记住位置** enabled. When a window reopens, Light Screen tries to restore its last position and size for this display combination. |
| Return to a saved layout | Open **工作区** and save the current arrangement. Restore it from the menu or assign a global shortcut. **用当前布局更新** updates the saved snapshot. |
| Switch between desk and laptop | Save a default workspace for each connected display combination, then enable **跟随显示器切换**. Two different pairs of displays can have different defaults. |
| Leave an app out of tiling | Use the inclusion switch for the frontmost app. Each workspace also lets you choose which apps to launch on restore. |

### Local 0.2 builds

First-time users can practice on sample windows before applying a layout. Laptop, landscape external and portrait screens have separate defaults. Drop a title bar on another display to tile it there. Select the count in a preview cell to bring a stacked window forward. A newly opened window that cannot fit can float or temporarily occupy a single cell on that screen.

Settings includes shortcuts, app exclusions, live permission status, a resumable welcome guide and a manual GitHub release check. Upgrades keep existing settings and workspaces.

In 0.1.0, position memory starts enabled. Automatic tiling and switching start off. The first workspace saved for a display combination becomes its default. You can change the default in the workspace’s **…** menu.

## Which windows are managed?

Light Screen works with ordinary movable windows on the visible macOS desktop. Extra open windows remain open when you restore a workspace. Reopened documents belonging to the same app can trade positions. Full-screen, minimized and modal windows are skipped. Version 0.2.0 uses the size the app accepts when it cannot fit a cell. If macOS cannot distinguish two identical displays, you can identify them in Settings.

Workspace names, application identifiers and window geometry are stored locally in `~/Library/Application Support/LightScreen/state.json`. Window matching uses app identity and geometry. Light Screen does not record document titles or upload layouts. macOS window-control permission is required.

## Development and license

```sh
./scripts/test.sh
./scripts/build-app.sh
./scripts/build-dmg.sh
```

The DMG and its SHA-256 file are written to `dist/0.2.1/` when building this version. The project is MIT licensed. Shoji inspired the menu bar interaction. [MIT license](LICENSE) · [Shoji](https://shojimac.com/) · [Release guide](docs/RELEASING.md) · [Report an issue](https://github.com/AnthonyChenny/light-screen/issues)
