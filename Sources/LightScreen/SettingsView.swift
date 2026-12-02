import SwiftUI
import UniformTypeIdentifiers

enum SettingsSection: String, CaseIterable, Identifiable {
    case screens = "显示器与布局"
    case spaces = "工作区与记忆"
    case shortcuts = "快捷键"
    case apps = "不平铺的 App"
    case access = "辅助功能权限"
    case welcome = "欢迎导览"
    case about = "关于轻屏"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .screens: return "display.2"
        case .spaces: return "square.stack.3d.up"
        case .shortcuts: return "command"
        case .apps: return "rectangle.slash"
        case .access: return "hand.raised"
        case .welcome: return "play.rectangle"
        case .about: return "info.circle"
        }
    }
}

struct PermissionRow: View {
    @ObservedObject var engine: DeskEngine
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: engine.trusted ? "checkmark.circle.fill" : "pause.circle.fill")
                    .foregroundStyle(engine.trusted ? .green : .orange)
                Text(engine.trusted ? "已授权" : "未授权 · 窗口整理已暂停").fontWeight(.medium)
                Spacer()
                Button("打开系统设置") { engine.requestAccess() }
            }
            Text("在系统设置中允许轻屏调整窗口。更改开关后，这里的状态会自动更新。")
                .foregroundStyle(.secondary)
            if !engine.trusted {
                Text("当前运行位置　" + Bundle.main.bundleURL.path)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}

struct RulePicker: View {
    let screen: DisplayInfo
    @Binding var rule: TileRule
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: screen.isBuiltin ? "laptopcomputer" : "display")
            Text(screen.name).lineLimit(1)
            Spacer()
            Picker("布局", selection: $rule.kind) {
                ForEach(LayoutKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }.labelsHidden().fixedSize()
            Picker("格数", selection: $rule.limit) {
                ForEach(1...4, id: \.self) { Text("\($0) 格").tag($0) }
            }.labelsHidden().fixedSize()
        }
    }
}

struct ShortcutSettings: View {
    @ObservedObject var engine: DeskEngine
    @ObservedObject var keys: WorkspaceHotKeys
    @PanelState private var recording: UUID?
    @PanelState private var feedback = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            ForEach(AppCommand.allCases) { command in
                row(command.label, id: command.id, value: engine.state.commandKeys?[command.rawValue]) {
                    value in
                    engine.setCommandKey(value, for: command)
                }
            }
            Divider()
            if AppCommand.allCases.contains(where: { engine.state.commandKeys?[$0.rawValue] == nil }) {
                Button("使用建议快捷键") {
                    var issues = [String]()
                    for command in AppCommand.allCases
                    where engine.state.commandKeys?[command.rawValue] == nil {
                        if let issue = keys.assign(command.suggested, to: command.id) {
                            issues.append(command.label + "：" + issue)
                        } else {
                            engine.setCommandKey(command.suggested, for: command)
                        }
                    }
                    feedback = issues.isEmpty ? "建议快捷键已启用，可随时改键。" : issues.joined(separator: "　")
                }
            }
            if engine.workspaces.isEmpty {
                Text("保存工作区后，可在这里为它设置一键恢复。").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(engine.workspaces) { space in
                row("恢复「" + space.name + "」", id: space.id, value: space.shortcut) {
                    engine.setShortcut($0, for: space.id)
                }
            }
            if !feedback.isEmpty { Text(feedback).font(.caption).foregroundStyle(.secondary) }
        }.onDisappear {
            keys.recording = false
            recording = nil
        }
    }

    private func row(_ label: String, id: UUID, value: Shortcut?, save: @escaping (Shortcut?) -> Void)
        -> some View
    {
        HStack {
            Text(label)
            Spacer()
            if recording == id {
                ZStack {
                    Text("按下组合键 · Esc 取消").foregroundStyle(.secondary)
                    ShortcutRecorder(
                        record: { chord in
                            if let error = keys.assign(chord, to: id) {
                                feedback = error
                            } else {
                                save(chord)
                                feedback = "已保存，可以试按这组快捷键。"
                            }
                            recording = nil
                            keys.recording = false
                        },
                        cancel: {
                            recording = nil
                            keys.recording = false
                        }, invalid: { feedback = "请同时按住 ⌘、⌥ 或 ⌃。" })
                }.frame(width: 170, height: 24)
            } else {
                if let error = keys.failures[id] {
                    Image(systemName: "exclamationmark.triangle").help(error)
                }
                Button(value.map(WorkspaceHotKeys.text) ?? "录入快捷键") {
                    feedback = ""
                    recording = id
                    keys.recording = true
                }
                if value != nil {
                    Button {
                        _ = keys.assign(nil, to: id)
                        save(nil)
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.plain).help("清除快捷键")
                }
            }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var engine: DeskEngine
    @ObservedObject var keys: WorkspaceHotKeys
    let openGuide: (Bool) -> Void
    let openSpaces: () -> Void
    @PanelState private var section: SettingsSection = .screens
    @PanelState private var search = ""
    @StateObject private var updater = UpdateChecker()

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Label("轻屏设置", systemImage: "rectangle.split.2x1.fill").font(.title3.bold()).padding(
                    .bottom, 14)
                ForEach(SettingsSection.allCases) { item in
                    Button {
                        section = item
                    } label: {
                        Label(item.rawValue, systemImage: item.symbol).font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                            .background(
                                section == item ? Color.accentColor.opacity(0.16) : .clear,
                                in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain)
                }
                Spacer()
            }.padding(16).frame(width: 194).background(.regularMaterial)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(section.rawValue).font(.system(size: 25, weight: .bold))
                    content
                }.frame(maxWidth: .infinity, alignment: .leading).padding(26)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(minWidth: 700, minHeight: 425)
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .screens:
            Toggle("开关窗口时自动平铺", isOn: Binding(get: { engine.autoTile }, set: engine.setAuto)).disabled(
                !engine.trusted)
            Toggle(
                "悬停激活窗口", isOn: Binding(get: { engine.state.hoverFocus == true }, set: engine.setHover))
            ForEach(engine.displays) { screen in
                RulePicker(
                    screen: screen,
                    rule: Binding(
                        get: { engine.rule(for: screen.id) }, set: { engine.setRule($0, for: screen.id) }))
            }
            ForEach(engine.unresolvedDisplays) { s in
                Menu("辨认「" + s.name + "」") {
                    ForEach(engine.displayRoles.keys.sorted(), id: \.self) { id in
                        Button(engine.displayRoles[id] ?? id) { engine.identify(s.id, as: id) }
                    }
                    Button("登记为这块屏幕") { engine.identify(s.id, as: nil) }
                }
            }
        case .spaces:
            Toggle("记住手动调整的大小和位置", isOn: Binding(get: { engine.remember }, set: engine.setRemember))
            Toggle("跟随显示器切换工作区", isOn: Binding(get: { engine.followDisplays }, set: engine.setFollow))
            ForEach(engine.workspaces) { w in
                HStack {
                    VStack(alignment: .leading) {
                        Text(w.name)
                        WorkspaceStrip(workspace: w)
                    }
                    Spacer()
                    Button("恢复") { engine.restore(w.id) }.disabled(!engine.trusted)
                }
            }
            Button("管理与保存工作区…", action: openSpaces)
        case .shortcuts: ShortcutSettings(engine: engine, keys: keys)
        case .apps:
            Text("这些应用保持自由摆放，整理和恢复工作区时会跳过。").foregroundStyle(.secondary)
            HStack {
                TextField("搜索已排除的应用", text: $search)
                Button("添加应用…", action: selectApp)
            }
            let matches = engine.excluded.sorted().filter {
                search.isEmpty || appName($0).localizedCaseInsensitiveContains(search)
            }
            if matches.isEmpty {
                Text(search.isEmpty ? "尚未排除任何应用" : "没有匹配的应用").foregroundStyle(.secondary)
            }
            ForEach(matches, id: \.self) { app in
                HStack {
                    ApplicationIcon(app: app, size: 28)
                    Text(appName(app))
                    Spacer()
                    Button("重新纳入") { engine.setIncluded(app, true) }
                }
            }
            Divider()
            Text("尺寸受限的窗口").font(.headline)
            if engine.state.mutedSizeAlerts?.isEmpty != false {
                Text("窗口放不进分栏时，轻屏会在它所在的屏幕上提示。").foregroundStyle(.secondary)
            }
            ForEach((engine.state.mutedSizeAlerts ?? []).sorted(), id: \.self) { app in
                HStack {
                    Text(appName(app))
                    Spacer()
                    Button("恢复提示") { engine.unmute(app) }
                }
            }
        case .access: PermissionRow(engine: engine)
        case .welcome:
            Text("在示例桌面练习拖动和堆叠，查看快捷键和当前的显示器配置。").foregroundStyle(.secondary)
            HStack {
                Button("打开欢迎导览") { openGuide(false) }.buttonStyle(.borderedProminent)
                Button("从头查看") { openGuide(true) }
            }
        case .about:
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading) {
                    Text("轻屏 · Light Screen").font(.headline)
                    Text("版本 " + UpdateChecker.installed).foregroundStyle(.secondary)
                }
            }
            Button(updater.result == .failed ? "重新检查" : "检查更新") { Task { await updater.check() } }
                .disabled(updater.result == .checking)
            switch updater.result {
            case .idle: EmptyView()
            case .checking: ProgressView("正在查询 GitHub Releases…")
            case .current: Text("已是最新版本")
            case .failed: Text("检查失败，请检查网络后重试。").foregroundStyle(.secondary)
            case .available(let release):
                Text("发现新版本 " + release.version).font(.headline)
                if !release.notes.isEmpty { Text(release.notes).textSelection(.enabled) }
                if let url = release.download { Link("下载 DMG", destination: url) }
                Link("查看发布说明", destination: release.page)
            }
        }
    }

    private func appName(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension()
            .lastPathComponent ?? id
    }
    private func selectApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "加入排除列表"
        if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier {
            engine.setIncluded(id, false)
        }
    }
}
