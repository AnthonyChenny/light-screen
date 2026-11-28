import AppKit
import Combine
import SwiftUI

// Select the back-deployable property wrapper on SDKs that also expose a State macro.
typealias PanelState<Value> = SwiftUI.State<Value>

final class MenuController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let engine = DeskEngine()
    private let hotKeys = WorkspaceHotKeys()
    private let popover = NSPopover()
    private var item: NSStatusItem?
    private var updates: AnyCancellable?
    private var updateQueued = false
    private let navigation = PanelNavigation()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        if let button = item.button {
            button.action = #selector(togglePanel)
            button.target = self
            button.setAccessibilityLabel("\(appDisplayName)，窗口与工作区")
        }
        let root = PanelView(engine: engine, keys: hotKeys, navigation: navigation)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        popover.contentViewController = host
        popover.contentSize = NSSize(width: 338, height: 570)
        popover.behavior = .transient
        popover.delegate = self
        hotKeys.onTrigger = { [weak self] id in self?.engine.restore(id) }
        updates = engine.objectWillChange.sink { [weak self] _ in self?.queuePresentationUpdate() }
        engine.start()
        updatePresentation()
        if !UserDefaults.standard.bool(forKey: "hasShownWelcome") {
            UserDefaults.standard.set(true, forKey: "hasShownWelcome")
            DispatchQueue.main.async { [weak self] in self?.showPanel() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return true
    }

    private func queuePresentationUpdate() {
        guard !updateQueued else { return }
        updateQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.updateQueued = false
            self?.updatePresentation()
        }
    }

    private func updatePresentation() {
        hotKeys.sync(engine.workspaces)
        let symbol = engine.autoTile && engine.trusted ? "rectangle.split.2x1.fill" : "rectangle.split.2x1"
        item?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: appDisplayName)
        item?.button?.image?.isTemplate = true
        item?.button?.toolTip = engine.trusted ? "\(appDisplayName) · 窗口与工作区" : "\(appDisplayName) · 等待窗口控制授权"
    }

    @objc private func togglePanel() {
        if popover.isShown { popover.performClose(nil) } else { showPanel() }
    }

    private func showPanel() {
        guard let button = item?.button else { return }
        engine.refresh()
        // AppKit places the origin at the bottom of the primary display; AX uses the top.
        let mouse = NSEvent.mouseLocation
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let point = CGPoint(x: mouse.x, y: top - mouse.y)
        if let hovered = engine.displays.first(where: { $0.frame.contains(point) }) {
            engine.screenID = hovered.id
        } else if engine.screenID == nil {
            engine.screenID = engine.displays.first?.id
        }
        if let front = engine.frontApp, front != Bundle.main.bundleIdentifier {
            navigation.frontApp = front
        }
        let room = (button.window?.screen?.visibleFrame.height ?? 700) - 34
        popover.contentSize = NSSize(width: 338, height: min(595, max(220, room)))
        if !popover.isShown { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        hotKeys.recording = false
        navigation.page = .main
    }
}

enum PanelPage: Hashable {
    case main, spaces, settings, save
    case edit(UUID)
}

final class PanelNavigation: ObservableObject {
    @Published var page: PanelPage = .main
    @Published var frontApp: String?
}

extension LayoutKind {
    fileprivate var label: String {
        switch self {
        case .grid: return "网格"
        case .columns: return "分栏"
        case .rows: return "分行"
        case .side: return "主次"
        }
    }
}

struct PanelView: View {
    @ObservedObject var engine: DeskEngine
    @ObservedObject var keys: WorkspaceHotKeys
    @ObservedObject var navigation: PanelNavigation
    @PanelState private var newName = ""
    @PanelState private var localNotice = ""
    @Environment(\.colorScheme) private var appearance

    private var screen: DisplayInfo? {
        engine.displays.first { $0.id == engine.screenID } ?? engine.displays.first
    }
    private var active: Workspace? { engine.workspaces.first { $0.id == engine.activeID } }
    private var front: String? { navigation.frontApp ?? engine.frontApp }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch navigation.page {
                case .main: mainPage
                case .spaces: workspacePage
                case .settings: settingsPage
                case .save: savePage
                case .edit(let id):
                    if let workspace = engine.workspaces.first(where: { $0.id == id }) {
                        WorkspaceEditor(
                            engine: engine, keys: keys, workspace: workspace,
                            back: { navigation.page = .spaces }
                        )
                        .id(id)
                    } else {
                        backHeader("工作区", to: .spaces)
                        Text("这个工作区已经删除。").foregroundStyle(.secondary)
                    }
                }
                if !localNotice.isEmpty {
                    Text(localNotice).font(.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
                if !engine.status.isEmpty {
                    Text(engine.status).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("整理状态，\(engine.status)")
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            appearance == .dark ? Color(nsColor: .windowBackgroundColor) : Color(red: 0.965, green: 0.965, blue: 0.973)
        )
        .onChange(of: navigation.page) { _, _ in localNotice = "" }
    }

    private var permissionHelp: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        if version.majorVersion == 27 && version.minorVersion < 3 {
            return "在“隐私与安全性 → 设备控制和数据访问”中打开“\(appDisplayName)”的开关。"
        }
        return "点“前往授权”，在系统打开的权限页面中允许“\(appDisplayName)”控制应用窗口。"
    }

    @ViewBuilder private var mainPage: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "rectangle.split.2x1.fill").resizable().scaledToFit().frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(appDisplayName).font(.headline)
                HStack(spacing: 5) {
                    Circle().fill(engine.trusted ? (engine.autoTile ? Color.green : Color.secondary) : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(engine.trusted ? (engine.autoTile ? "自动平铺已开启" : "自动平铺已暂停") : "等待窗口控制授权")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle("自动平铺", isOn: Binding(get: { engine.autoTile }, set: { engine.setAuto($0) }))
                .labelsHidden().toggleStyle(.switch).disabled(!engine.trusted)
        }
        if !engine.trusted {
            VStack(alignment: .leading, spacing: 7) {
                Label("允许「\(appDisplayName)」调整其他应用的窗口", systemImage: "hand.raised")
                    .font(.system(size: 12, weight: .semibold))
                Text(permissionHelp)
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("前往授权") { engine.requestAccess() }.buttonStyle(.borderedProminent)
                    Button("重新检查") { engine.refresh() }
                }
            }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        }
        if let screen {
            let rule = engine.rule(for: screen.id)
            let targetWindows = windows(on: screen)
            ScreenPreview(windows: targetWindows, screen: screen, frontApp: front)
            HStack {
                Text("此屏幕上的窗口").fontWeight(.semibold)
                Spacer()
                Menu {
                    ForEach(engine.displays, id: \.id) { display in
                        Button {
                            engine.screenID = display.id
                        } label: {
                            selectionLabel(display.name, selected: screen.id == display.id)
                        }
                    }
                } label: {
                    Text("\(screen.name) · \(rule.kind.label)").lineLimit(1)
                }.menuStyle(.borderlessButton).fixedSize().font(.caption)
                    .accessibilityLabel("选择显示器，当前\(screen.name)")
            }.font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 2) {
                ForEach([LayoutKind.grid, .columns, .rows, .side], id: \.self) { kind in
                    Button {
                        engine.setRule(TileRule(kind: kind, limit: rule.limit), for: screen.id)
                    } label: {
                        LayoutGlyph(kind: kind, count: kind == .grid ? 4 : 3)
                            .frame(width: 31, height: 15).foregroundStyle(Color.secondary)
                            .frame(maxWidth: .infinity).frame(height: 24)
                            .background(
                                rule.kind == kind ? Color(nsColor: .controlBackgroundColor) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                    }.buttonStyle(.plain).help(kind.label).accessibilityLabel(kind.label)
                        .accessibilityAddTraits(rule.kind == kind ? .isSelected : [])
                }
            }.padding(2).background(subtleFill, in: RoundedRectangle(cornerRadius: 7))
            HStack(spacing: 5) {
                ForEach(1...4, id: \.self) { n in
                    let selected = rule.limit == n
                    Button {
                        engine.setRule(TileRule(kind: rule.kind, limit: n), for: screen.id)
                    } label: {
                        VStack(spacing: 4) {
                            LayoutGlyph(kind: rule.kind, count: n).frame(width: 40, height: 18)
                                .foregroundStyle(selected ? Color.accentColor : .secondary.opacity(0.45))
                            Text("\(n)").font(.caption)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(
                            selected ? Color.accentColor.opacity(0.13) : subtleFill,
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .overlay {
                            if selected { RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 1.4) }
                        }
                    }.buttonStyle(.plain).accessibilityLabel("最多平铺 \(n) 个窗口")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        HStack(spacing: 5) {
            tileAction("重新平铺", "arrow.clockwise", enabled: engine.trusted) { engine.tileNow() }
            tileAction("记住位置", "bookmark", selected: engine.remember) { engine.setRemember(!engine.remember) }
            tileAction("恢复布局", "clock.arrow.circlepath", enabled: active != nil && engine.trusted) {
                if let id = active?.id { engine.restore(id) }
            }
        }
        Divider()
        disclosure("工作区", "rectangle.stack", detail: active?.name ?? "查看与保存") { navigation.page = .spaces }
        if engine.workspaces.isEmpty && engine.trusted {
            Button("保存当前布局为第一个工作区…") { showSave() }.controlSize(.small)
        }
        if let app = front {
            Divider()
            let name = appName(app)
            HStack {
                ApplicationIcon(app: app, size: 20)
                Text("将\(name)纳入平铺").lineLimit(1)
                Spacer()
                Toggle(
                    "将\(name)纳入平铺",
                    isOn: Binding(
                        get: { !engine.excluded.contains(app) },
                        set: { engine.setIncluded(app, $0) })
                )
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
        }
        Divider()
        disclosure("设置", "slider.horizontal.3") { navigation.page = .settings }
        Divider()
        Button {
            NSApp.terminate(nil)
        } label: {
            Label("退出「\(appDisplayName)」", systemImage: "power").font(.caption)
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
    }

    private var subtleFill: Color { Color.primary.opacity(0.065) }

    private func windows(on display: DisplayInfo) -> [LiveWindow] {
        engine.windows.filter { window in
            guard !engine.excluded.contains(window.app) else { return false }
            let biggest = engine.displays.max { a, b in
                area(a.frame.intersection(window.frame)) < area(b.frame.intersection(window.frame))
            }
            return biggest?.id == display.id && window.frame.intersects(display.frame)
        }
    }

    private func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
    private func appName(_ app: String) -> String {
        engine.windows.first(where: { $0.app == app })?.name ?? NSRunningApplication.runningApplications(
            withBundleIdentifier: app
        ).first?.localizedName ?? app
    }

    private func tileAction(
        _ title: String, _ icon: String, selected: Bool = false,
        enabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 15))
                Text(title).font(.caption)
            }.frame(maxWidth: .infinity).padding(.vertical, 6)
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .background(
                    selected ? Color.accentColor.opacity(0.13) : subtleFill, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).disabled(!enabled)
    }

    private func disclosure(
        _ title: String, _ icon: String, detail: String = "",
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
                Text(title)
                Spacer()
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func backHeader(_ title: String, to page: PanelPage) -> some View {
        HStack {
            Button {
                navigation.page = page
            } label: {
                Image(systemName: "chevron.left").frame(width: 20, height: 22)
            }.buttonStyle(.plain).accessibilityLabel("返回")
            Text(title).font(.headline)
            Spacer()
        }
    }

    @ViewBuilder private var workspacePage: some View {
        backHeader("工作区", to: .main)
        if engine.workspaces.isEmpty {
            Text("先把窗口摆到合适的位置，再把这套布局存为工作区。").foregroundStyle(.secondary)
        }
        ForEach(engine.workspaces, id: \.id) { item in
            let selected = engine.activeID == item.id
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(item.name).fontWeight(.semibold).lineLimit(1)
                    if selected {
                        Text("使用中").font(.caption2.bold()).foregroundStyle(.green)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.green.opacity(0.12), in: Capsule())
                    }
                    Spacer()
                    Button {
                        navigation.page = .edit(item.id)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 26, height: 19)
                    }.buttonStyle(.plain).accessibilityLabel("管理\(item.name)")
                }
                Text(item.displayIDs.map(displayName).joined(separator: "、"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack(alignment: .bottom) {
                    WorkspaceStrip(workspace: item)
                    Spacer()
                    if let hotKey = item.shortcut {
                        Text(WorkspaceHotKeys.text(hotKey)).font(.caption2).foregroundStyle(.secondary)
                    }
                    Button(selected ? "恢复" : "切换") { engine.restore(item.id) }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .tint(selected ? .gray : .accentColor).disabled(!engine.trusted)
                }
                if keys.failures[item.id] != nil {
                    Label("快捷键冲突，请打开工作区设置。", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(10).background(
                selected ? Color.green.opacity(0.11) : subtleFill, in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 10).stroke(Color.green.opacity(0.3), lineWidth: 0.7) }
            }
        }
        Button {
            showSave()
        } label: {
            Label("将当前布局存为工作区…", systemImage: "plus")
                .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                .overlay {
                    RoundedRectangle(cornerRadius: 8).stroke(
                        .secondary.opacity(0.4), style: StrokeStyle(lineWidth: 0.9, dash: [3, 3]))
                }
        }.buttonStyle(.plain).disabled(!engine.trusted)
        Divider()
        Toggle(isOn: Binding(get: { engine.followDisplays }, set: { engine.setFollow($0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("跟随显示器切换").fontWeight(.medium)
                Text("连接或拔下显示器时，恢复对应布局。").font(.caption).foregroundStyle(.secondary)
            }
        }.toggleStyle(.switch).controlSize(.small)
    }

    private func displayName(_ id: String) -> String {
        engine.displays.first(where: { $0.id == id })?.name ?? engine.displayRoles[id] ?? "已断开的显示器"
    }

    private func showSave() {
        newName = ""
        navigation.page = .save
    }

    @ViewBuilder private var savePage: some View {
        backHeader("保存工作区", to: .spaces)
        Text(
            "\(engine.displays.count) 块显示器 · \(engine.windows.filter { !engine.excluded.contains($0.app) }.count) 个可管理窗口"
        )
        .font(.caption).foregroundStyle(.secondary)
        TextField("工作区名称，例如“三屏办公”", text: $newName).textFieldStyle(.roundedBorder)
            .onSubmit { finishSave() }
        Button("保存当前布局") { finishSave() }.buttonStyle(.borderedProminent)
            .disabled(!engine.trusted || newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Text("保存后，可以在工作区设置中绑定显示器组合、配置快捷键或选择要启动的应用。")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func finishSave() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if engine.workspaces.contains(where: { $0.name == name }) {
            localNotice = "已有同名工作区。请换个名字，或在已有工作区中选择“用当前布局更新”。"
            return
        }
        let previous = Set(engine.workspaces.map(\.id))
        engine.save(name)
        if let created = engine.workspaces.first(where: { !previous.contains($0.id) }) {
            navigation.page = .edit(created.id)
        }
    }

    @ViewBuilder private var settingsPage: some View {
        backHeader("设置", to: .main)
        Toggle("自动平铺", isOn: Binding(get: { engine.autoTile }, set: { engine.setAuto($0) }))
            .toggleStyle(.switch).disabled(!engine.trusted)
        Toggle("记住手动调整的位置", isOn: Binding(get: { engine.remember }, set: { engine.setRemember($0) }))
            .toggleStyle(.switch)
        Text("重开窗口时使用最近手调的位置。更新命名工作区时才覆盖它保存的布局。")
            .font(.caption).foregroundStyle(.secondary)
        Divider()
        HStack {
            Label("窗口控制权限", systemImage: "hand.raised")
            Spacer()
            if engine.trusted {
                Text("已授权").foregroundStyle(.secondary)
            } else {
                Button("前往授权") { engine.requestAccess() }
            }
        }
        if !engine.unresolvedDisplays.isEmpty {
            Divider()
            Text("确认显示器身份").fontWeight(.semibold)
            Text("这些屏幕的硬件信息不足以区分。请选择当前连接对应的显示器。")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(engine.unresolvedDisplays, id: \.id) { candidate in
                HStack {
                    Text(candidate.name).lineLimit(2)
                    Spacer()
                    Menu("指认") {
                        ForEach(engine.displayRoles.keys.sorted(), id: \.self) { id in
                            Button(engine.displayRoles[id] ?? "已保存的显示器") { engine.identify(candidate.id, as: id) }
                        }
                        Button("登记为这块屏幕") { engine.identify(candidate.id, as: nil) }
                    }.fixedSize()
                }
            }
        }
        Divider()
        disclosure("管理工作区和快捷键", "rectangle.stack") { navigation.page = .spaces }
        if !engine.excluded.isEmpty {
            Divider()
            Text("已排除的应用").fontWeight(.semibold)
            ForEach(engine.excluded.sorted(), id: \.self) { app in
                HStack {
                    ApplicationIcon(app: app, size: 18)
                    Text(appName(app)).lineLimit(1)
                    Spacer()
                    Button("重新纳入") { engine.setIncluded(app, true) }
                }
            }
        }
    }

    @ViewBuilder private func selectionLabel(_ text: String, selected: Bool) -> some View {
        if selected { Label(text, systemImage: "checkmark") } else { Text(text) }
    }
}
