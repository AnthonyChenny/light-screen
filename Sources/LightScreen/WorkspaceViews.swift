import AppKit
import SwiftUI

struct ApplicationIcon: View {
    let app: String
    let size: CGFloat
    private static let cache = NSCache<NSString, NSImage>()

    private var image: NSImage? {
        if let saved = Self.cache.object(forKey: app as NSString) { return saved }
        let icon =
            NSRunningApplication.runningApplications(withBundleIdentifier: app).first?.icon
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app).map {
                NSWorkspace.shared.icon(forFile: $0.path)
            }
        if let icon { Self.cache.setObject(icon, forKey: app as NSString) }
        return icon
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "macwindow").resizable().foregroundStyle(.secondary)
            }
        }.scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// Bounding boxes use top-left unit coordinates so a remembered 60:40 split remains visible.
private struct PreviewCell: Identifiable {
    let id: String
    let app: String
    let name: String
    let rect: CGRect
}

private struct LayoutMap: View {
    let cells: [PreviewCell]
    let focusedID: String?
    let small: Bool

    var body: some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            ZStack(alignment: .topLeading) {
                ForEach(cells) { cell in
                    let projected = CGRect(
                        x: cell.rect.minX * bounds.width, y: cell.rect.minY * bounds.height,
                        width: cell.rect.width * bounds.width, height: cell.rect.height * bounds.height
                    )
                    .intersection(bounds)
                    if !projected.isNull && projected.width > 2 && projected.height > 2 {
                        let box = projected.insetBy(
                            dx: min(small ? 1 : 2, projected.width / 4),
                            dy: min(small ? 1 : 2, projected.height / 4))
                        let selected = cell.id == focusedID
                        let shape = RoundedRectangle(cornerRadius: small ? 2 : 6)
                        VStack(spacing: 2) {
                            ApplicationIcon(
                                app: cell.app, size: min(small ? 12 : 23, max(3, box.width - 2), max(3, box.height - 2))
                            )
                            if !small && box.width >= 44 && box.height >= 39 {
                                Text(cell.name).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.frame(width: box.width, height: box.height)
                            .background(
                                selected
                                    ? Color.accentColor.opacity(0.09) : (small ? Color.primary.opacity(0.075) : .clear),
                                in: shape
                            )
                            .overlay {
                                shape.strokeBorder(
                                    selected ? Color.accentColor : Color.secondary.opacity(0.40),
                                    lineWidth: selected ? 1.5 : (small ? 0.4 : 0.9))
                            }
                            .clipShape(shape)
                            .position(x: box.midX, y: box.midY)
                            .accessibilityLabel(cell.name)
                    }
                }
            }.frame(width: bounds.width, height: bounds.height)
        }
    }
}

struct ScreenPreview: View {
    let windows: [LiveWindow]
    let screen: DisplayInfo
    let frontApp: String?

    var body: some View {
        let frame = screen.visible
        let cells: [PreviewCell] = windows.compactMap { item in
            guard frame.width > 0, frame.height > 0 else { return nil }
            let box = CGRect(
                x: (item.frame.minX - frame.minX) / frame.width,
                y: (item.frame.minY - frame.minY) / frame.height,
                width: item.frame.width / frame.width, height: item.frame.height / frame.height)
            return PreviewCell(id: String(item.id), app: item.app, name: item.name, rect: box)
        }
        let focused = cells.first(where: { $0.app == frontApp })
        ZStack {
            if cells.isEmpty {
                RoundedRectangle(cornerRadius: 7).strokeBorder(.secondary.opacity(0.3), lineWidth: 1)
                Text("此屏没有可平铺的窗口").font(.caption).foregroundStyle(.secondary)
            } else {
                LayoutMap(cells: Array(cells.reversed()), focusedID: focused?.id, small: false)
            }
        }.aspectRatio(max(0.3, min(4, frame.width / max(1, frame.height))), contentMode: .fit)
            .frame(maxWidth: .infinity).frame(height: 122).padding(.horizontal, 5)
    }
}

struct WorkspaceStrip: View {
    let workspace: Workspace

    var body: some View {
        HStack(spacing: 4) {
            ForEach(workspace.displayIDs, id: \.self) { id in
                let slots = workspace.slots.enumerated().compactMap { index, slot -> PreviewCell? in
                    guard slot.placement.displayID == id else { return nil }
                    return PreviewCell(id: String(index), app: slot.app, name: slot.name, rect: slot.placement.unit)
                }
                LayoutMap(cells: slots, focusedID: nil, small: true)
                    .frame(width: 48, height: 29).padding(1)
                    .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
            }
        }.accessibilityLabel("工作区包含 \(workspace.displayIDs.count) 块显示器、\(workspace.slots.count) 个窗口位置")
    }
}

struct LayoutGlyph: View {
    let kind: LayoutKind
    let count: Int
    var body: some View {
        Canvas { ctx, size in
            for rect in boxes {
                let scaled = CGRect(
                    x: rect.minX * size.width, y: rect.minY * size.height,
                    width: rect.width * size.width, height: rect.height * size.height
                )
                .insetBy(dx: 0.8, dy: 0.8)
                ctx.fill(Path(roundedRect: scaled, cornerRadius: 1.3), with: .foreground)
            }
        }.accessibilityHidden(true)
    }
    private var boxes: [CGRect] {
        func parts(_ n: Int, _ horizontal: Bool, in area: CGRect) -> [CGRect] {
            (0..<n).map { index in
                if horizontal {
                    let w = area.width / CGFloat(n)
                    return CGRect(x: area.minX + CGFloat(index) * w, y: area.minY, width: w, height: area.height)
                }
                let h = area.height / CGFloat(n)
                return CGRect(x: area.minX, y: area.minY + CGFloat(index) * h, width: area.width, height: h)
            }
        }
        let area = CGRect(x: 0, y: 0, width: 1, height: 1)
        if count <= 1 { return [area] }
        switch kind {
        case .columns: return parts(count, true, in: area)
        case .rows: return parts(count, false, in: area)
        case .grid where count == 4:
            return parts(2, false, in: area).flatMap { parts(2, true, in: $0) }
        case .grid, .side:
            let main: CGFloat = kind == .side ? 0.60 : 0.5
            let left = CGRect(x: 0, y: 0, width: main, height: 1)
            let right = CGRect(x: main, y: 0, width: 1 - main, height: 1)
            return [left] + parts(count - 1, false, in: right)
        }
    }
}

struct WorkspaceEditor: View {
    @ObservedObject var engine: DeskEngine
    @ObservedObject var keys: WorkspaceHotKeys
    let workspace: Workspace
    let back: () -> Void
    @PanelState private var draftName = ""
    @PanelState private var message = ""
    @PanelState private var recording = false
    @PanelState private var confirmation: Confirmation?

    private enum Confirmation { case update, delete }

    var body: some View {
        HStack {
            Button(action: back) { Image(systemName: "chevron.left").frame(width: 20, height: 22) }
                .buttonStyle(.plain).accessibilityLabel("返回工作区")
            Text("工作区设置").font(.headline)
        }
        TextField("工作区名称", text: $draftName).textFieldStyle(.roundedBorder)
        if draftName.trimmingCharacters(in: .whitespacesAndNewlines) != workspace.name {
            Button("保存名称") { rename() }.controlSize(.small)
        }
        WorkspaceStrip(workspace: workspace)
        HStack {
            if engine.defaultWorkspace(for: workspace.displayIDs) == workspace.id {
                Label("此屏幕组合的默认工作区", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
            } else {
                Button("设为此屏幕组合的默认工作区") { engine.bindDefault(workspace.id) }
                    .controlSize(.small)
            }
        }
        Divider()
        Text("切换快捷键").fontWeight(.semibold)
        if recording {
            HStack {
                Text("按下新快捷键，Esc 取消").font(.caption)
                Spacer()
                Button("取消") { stopRecording() }.controlSize(.small)
            }.padding(8)
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(.tint) }
                .background {
                    ShortcutRecorder(
                        record: { candidate in
                            if let failure = keys.assign(candidate, to: workspace.id) {
                                message = failure
                                return
                            }
                            engine.setShortcut(candidate, for: workspace.id)
                            message = ""
                            stopRecording()
                        }, cancel: stopRecording,
                        invalid: {
                            message = "请同时按住 ⌘、⌥ 或 ⌃ 中的至少一个修饰键。"
                        }
                    ).frame(width: 1, height: 1)
                }
        } else {
            HStack {
                Text(workspace.shortcut.map(WorkspaceHotKeys.text) ?? "未设置").font(.caption)
                Spacer()
                Button("录制…") {
                    keys.recording = true
                    recording = true
                    message = ""
                }
                if workspace.shortcut != nil {
                    Button("清除") {
                        _ = keys.assign(nil, to: workspace.id)
                        engine.setShortcut(nil, for: workspace.id)
                        message = ""
                    }
                }
            }.controlSize(.small)
        }
        if let failure = keys.failures[workspace.id] { Text(failure).font(.caption).foregroundStyle(.orange) }
        Divider()
        Text("切换时自动启动").fontWeight(.semibold)
        Text("勾选的应用若未运行，会在恢复这个工作区时打开。").font(.caption).foregroundStyle(.secondary)
        ForEach(Array(Set(workspace.slots.map(\.app))).sorted(), id: \.self) { app in
            Toggle(
                isOn: Binding(
                    get: { workspace.launchApps.contains(app) },
                    set: { enabled in
                        var desired = workspace.launchApps
                        if enabled { desired.insert(app) } else { desired.remove(app) }
                        engine.setLaunchApps(desired, for: workspace.id)
                    })
            ) {
                HStack {
                    ApplicationIcon(app: app, size: 17)
                    Text(workspace.slots.first(where: { $0.app == app })?.name ?? app)
                }
            }.toggleStyle(.checkbox)
        }
        Divider()
        if let confirmation {
            Text(confirmation == .delete ? "删除“\(workspace.name)”及其保存的布局？" : "用当前屏幕和窗口的位置覆盖“\(workspace.name)”？")
                .font(.caption)
            HStack {
                Button("取消") { self.confirmation = nil }
                Button(confirmation == .delete ? "确认删除" : "确认更新") {
                    switch confirmation {
                    case .delete:
                        engine.delete(workspace.id)
                        if !engine.workspaces.contains(where: { $0.id == workspace.id }) { back() }
                    case .update:
                        engine.update(workspace.id)
                    }
                    self.confirmation = nil
                }
            }.controlSize(.small)
        } else {
            HStack {
                Button("用当前布局更新…") { confirmation = .update }.disabled(!engine.trusted)
                Spacer()
                Button("删除…", role: .destructive) { confirmation = .delete }
            }.controlSize(.small)
        }
        if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
        Color.clear.frame(height: 1)
            .onAppear { draftName = workspace.name }
            .onDisappear { keys.recording = false }
    }

    private func rename() {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            message = "请输入工作区名称。"
            return
        }
        guard !engine.workspaces.contains(where: { $0.id != workspace.id && $0.name == name }) else {
            message = "已有同名工作区。"
            return
        }
        engine.rename(workspace.id, to: name)
        message = ""
    }

    private func stopRecording() {
        recording = false
        keys.recording = false
    }
}
