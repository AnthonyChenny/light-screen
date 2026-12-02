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
    private var settingsWindow: NSWindow?
    private var guideWindow: NSWindow?
    private var guideSession: GuideSession?
    private let overlays = DesktopOverlays()
    private var newInstall = false

    private func present<Content: View>(title: String, size: NSSize, view: Content) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.contentViewController = NSHostingController(rootView: view)
        window.setContentSize(size)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return window
    }

    private func openSettings() {
        popover.performClose(nil)
        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = SettingsView(
            engine: engine, keys: hotKeys, openGuide: { [weak self] in self?.openGuide(restart: $0) },
            openSpaces: { [weak self] in
                self?.showPanel()
                self?.navigation.page = .spaces
            })
        settingsWindow = present(title: "轻屏设置", size: NSSize(width: 780, height: 475), view: view)
    }

    private func openGuide(restart: Bool) {
        popover.performClose(nil)
        if let guideWindow, guideWindow.isVisible, let session = guideSession {
            if restart { session.page = 0 }
            guideWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let session = GuideSession(restart: restart)
        guideSession = session
        let guide = WelcomeGuide(
            engine: engine, keys: hotKeys, session: session,
            close: { [weak self] in self?.guideWindow?.close() },
            newInstall: newInstall && UserDefaults.standard.bool(forKey: "guideNewInstall"))
        guideWindow = present(title: "轻屏 · 欢迎导览", size: NSSize(width: 760, height: 455), view: guide)
    }

    func applicationDidBecomeActive(_ notification: Notification) { engine.permissionChangedIfNeeded() }

    private func trigger(_ id: UUID) {
        let command = AppCommand.allCases.first { $0.id == id }
        if guideWindow?.isKeyWindow == true, let session = guideSession {
            session.tested = command?.label ?? engine.workspaces.first(where: { $0.id == id })?.name ?? ""
            return
        }
        guard let command else {
            engine.restore(id)
            return
        }
        switch command {
        case .panel: togglePanel()
        case .arrange, .cycle:
            engine.refresh()
            let point = CGEvent(source: nil)?.location ?? .zero
            guard let screen = engine.displays.first(where: { $0.frame.contains(point) }) ?? engine.displays.first
            else {
                return
            }
            engine.screenID = screen.id
            if command == .arrange { engine.tileNow() } else { engine.cycleStack(on: screen) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        if let button = item.button {
            button.action = #selector(togglePanel)
            button.target = self
            button.setAccessibilityLabel("\(appDisplayName)，窗口与工作区")
        }
        navigation.openSettings = { [weak self] in self?.openSettings() }
        let root = PanelView(engine: engine, keys: hotKeys, navigation: navigation)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        popover.contentViewController = host
        popover.contentSize = NSSize(width: PanelView.width, height: 570)
        popover.behavior = .transient
        popover.delegate = self
        hotKeys.onTrigger = { [weak self] id in self?.trigger(id) }
        updates = engine.objectWillChange.sink { [weak self] _ in self?.queuePresentationUpdate() }
        let defaults = UserDefaults.standard
        newInstall =
            !defaults.bool(forKey: "hasShownWelcome") && !FileManager.default.fileExists(atPath: engine.store.file.path)
        engine.start()
        updatePresentation()
        if newInstall {
            defaults.set(true, forKey: "hasShownWelcome")
            defaults.set(true, forKey: "guideNewInstall")
            DispatchQueue.main.async { [weak self] in self?.openGuide(restart: false) }
        } else {
            newInstall = defaults.bool(forKey: "guideNewInstall") && !defaults.bool(forKey: "guideFinished")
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
        hotKeys.sync(engine.workspaces, commands: engine.state.commandKeys ?? [:])
        overlays.update(engine: engine)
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
        popover.contentSize = NSSize(width: PanelView.width, height: min(595, max(220, room)))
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
    case main, spaces, save
    case edit(UUID)
}

final class PanelNavigation: ObservableObject {
    @Published var page: PanelPage = .main
    @Published var frontApp: String?
    var openSettings: () -> Void = {}
}

extension LayoutKind {
    var label: String {
        switch self {
        case .grid: return "网格"
        case .columns: return "分栏"
        case .rows: return "分行"
        case .side: return "主次"
        }
    }
}

struct PanelView: View {
    static let width: CGFloat = 338
    static let inset: CGFloat = 14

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
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
            .padding(Self.inset)
        }
        .frame(width: Self.width)
        .background(
            appearance == .dark ? Color(nsColor: .windowBackgroundColor) : Color(red: 0.965, green: 0.965, blue: 0.973)
        )
        .onChange(of: navigation.page) { _, _ in localNotice = "" }
    }

    private var permissionHelp: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        if version.majorVersion == 27 && version.minorVersion < 3 {
            return "在「隐私与安全性 → 设备控制和数据访问」开启\(appDisplayName)。"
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
            DisplaySwitcher(
                displays: engine.displays, selected: screen,
                select: { engine.screenID = $0 })
            StackPreview(engine: engine, screen: screen)
            HStack {
                Text("布局").fontWeight(.semibold)
                Spacer()
                Picker(
                    "布局",
                    selection: Binding(
                        get: { rule.kind },
                        set: { engine.setRule(TileRule(kind: $0, limit: rule.limit), for: screen.id) })
                ) {
                    ForEach(LayoutKind.allCases, id: \.self) { Text($0.label).tag($0) }
                }.fixedSize().labelsHidden()
                Picker(
                    "格数",
                    selection: Binding(
                        get: { rule.limit },
                        set: { engine.setRule(TileRule(kind: rule.kind, limit: $0), for: screen.id) })
                ) {
                    ForEach(1...4, id: \.self) { Text("\($0) 格").tag($0) }
                }.fixedSize().labelsHidden()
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
        disclosure("设置", "slider.horizontal.3") { navigation.openSettings() }
        Divider()
        Button {
            NSApp.terminate(nil)
        } label: {
            Label("退出「\(appDisplayName)」", systemImage: "power").font(.caption)
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
    }

    private var subtleFill: Color { Color.primary.opacity(0.065) }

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

    @ViewBuilder private func selectionLabel(_ text: String, selected: Bool) -> some View {
        if selected { Label(text, systemImage: "checkmark") } else { Text(text) }
    }
}

struct DisplaySwitcher: View {
    let displays: [DisplayInfo]
    let selected: DisplayInfo
    let select: (String) -> Void

    var body: some View {
        if displays.count <= 3 {
            HStack(spacing: 4) {
                ForEach(displays) { display in
                    let isSelected = display.id == selected.id
                    Button { select(display.id) } label: {
                        Text(tabName(display))
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 26)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.15) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .accessibilityLabel(display.name)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .help(display.name)
                }
            }
            .padding(3)
            .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
        } else {
            Menu {
                ForEach(displays) { display in
                    Button { select(display.id) } label: {
                        if selected.id == display.id { Label(display.name, systemImage: "checkmark") }
                        else { Text(display.name) }
                    }
                }
            } label: {
                Text(selected.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel("选择显示器")
            .accessibilityValue(selected.name)
            .help(selected.name)
        }
    }

    private func tabName(_ display: DisplayInfo) -> String {
        // Same-model displays already have position labels such as “外接左屏”.
        guard display.name.hasPrefix("外接"), let separator = display.name.range(of: " · ") else {
            return display.name
        }
        return String(display.name[..<separator.lowerBound])
    }
}
