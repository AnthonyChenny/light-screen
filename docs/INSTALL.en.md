# Install Light Screen

[中文](INSTALL.zh-CN.md) · [Back to the project](../README.en.md)

## Install from the disk image

1. Download `light-screen-0.1.0-arm64.dmg` for your Apple Silicon Mac. [Download Light Screen 0.1.0](https://github.com/AnthonyChenny/light-screen/releases/download/v0.1.0/light-screen-0.1.0-arm64.dmg)
2. Open the DMG and drag **Light Screen** (轻屏) onto the **Applications** folder in the same window. Wait for Finder to finish copying.
3. Eject the disk image. In Finder, press **⇧⌘A** to open the shared Applications folder, launch Light Screen, then click the split-window icon in the menu bar.

The installed bundle is `/Applications/轻屏.app`. An earlier local build may live in your personal `~/Applications` folder. When moving from that version, quit it from the menu bar, move the personal copy to the Trash, then install from the DMG. Saved workspaces and window positions use the same per-user configuration file.

## Grant window control

Click **前往授权** in the panel. The pane on macOS 27.0.1 is called **Privacy & Security → Device Control and Data Access**. Earlier versions generally use **Privacy & Security → Accessibility**. Light Screen’s button opens System Settings for the installed macOS version.

Enable the app in the list. If it is missing, click **+**, press **⇧⌘G** in the file chooser and enter the path below. Confirm any system prompt, return to Light Screen and choose **重新检查** to recheck.

```text
/Applications/轻屏.app
```

Rebuilding an ad-hoc signed app can change the identity that macOS authorized. If the switch is on and Light Screen is still waiting, select the old Light Screen entry (an early build was called 归位), click **−** and add the installed copy using the path above.

In local 0.2.0 builds, go to **设置 → 辅助功能权限 → 打开系统设置** to manage access. The status refreshes automatically after macOS applies your change. **欢迎导览** opens the guide again and **关于轻屏** checks for published releases.

## Save your first workspace

1. Arrange your windows at your desk. Go to **工作区 → 将当前布局存为工作区…** to save a workspace, for example “Two displays.”
2. Disconnect the external display, arrange the laptop screen and save “Meeting.” Repeat for a three-display setup if you use one.
3. Enable **跟随显示器切换** to switch workspaces automatically. Use the **…** menu to change the default for a display combination. For reflow when windows open and close, enable **自动平铺** in the main panel.

## First launch and updates

The 0.1.0 package is ad-hoc signed and has not been notarized by Apple. If macOS cannot verify the developer, check the source and the SHA-256 published with the release. For a copy you trust, review the app-specific **Open Anyway** option in **System Settings → Privacy & Security** if macOS offers it. [Apple’s guide to opening apps](https://support.apple.com/en-us/102445)

To update, quit Light Screen and drag the new copy to the same Applications folder. Choose Replace when Finder prompts. Launch the installed copy and recheck window control.

## Removal and data

Quit the app and move `/Applications/轻屏.app` to the Trash. If you are removing the earlier personal installation, use `~/Applications/轻屏.app` instead. Ordinary removal preserves your layouts. To back them up, quit the app and copy this file.

```text
~/Library/Application Support/LightScreen/state.json
```

The file can contain workspace names, display identifiers and app names. When reporting a problem, describe the display combination and steps using sample names.
