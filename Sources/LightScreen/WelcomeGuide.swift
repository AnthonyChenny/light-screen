import SwiftUI

final class GuideSession: ObservableObject {
    private let defaults: UserDefaults
    @Published var page: Int { didSet { defaults.set(page, forKey: "guidePage") } }
    @Published var tested = ""
    init(defaults: UserDefaults = .standard, restart: Bool = false) {
        self.defaults = defaults
        page =
            restart || defaults.bool(forKey: "guideFinished")
            ? 0 : min(4, max(0, defaults.integer(forKey: "guidePage")))
        defaults.set(false, forKey: "guideFinished")
        defaults.set(page, forKey: "guidePage")
    }
    func finish() {
        defaults.set(true, forKey: "guideFinished")
        defaults.set(false, forKey: "guideNewInstall")
    }
}

struct WelcomeGuide: View {
    @ObservedObject var engine: DeskEngine
    @ObservedObject var keys: WorkspaceHotKeys
    @ObservedObject var session: GuideSession
    let close: () -> Void
    let newInstall: Bool
    @PanelState private var rules = [String: TileRule]()
    @PanelState private var excluded = Set<String>()
    @PanelState private var saveName = ""
    @PanelState private var initialized = false
    @PanelState private var note = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let titles = ["认识你的显示器", "允许轻屏调整窗口", "把窗口拖到另一块屏幕", "试用你的快捷键", "整理我的工作区"]
    private let instructions = [
        "轻屏会记住每块屏幕自己的布局。", "打开系统设置授权后，这里会自动更新。",
        "拖住 Safari 到右边的示例屏幕，再切回它下面的窗口。", "录入组合键后试按一次。练习只在导览中生效。",
        "检查每块屏的布局，再应用到当前桌面。",
    ]

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                Text("欢迎导览　\(session.page + 1) / 5").font(.subheadline.bold()).foregroundStyle(
                    Color.accentColor)
                Text(titles[session.page]).font(.system(size: 31, weight: .bold))
                Text(instructions[session.page]).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch session.page {
                        case 0:
                            ForEach(engine.displays) { screen in
                                HStack(spacing: 18) {
                                    Image(systemName: screen.isBuiltin ? "laptopcomputer" : "display").font(.title)
                                    VStack(alignment: .leading) {
                                        Text(screen.name).font(.headline)
                                        Text("\(Int(screen.visible.width)) × \(Int(screen.visible.height)) pt")
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    let rule = engine.rule(for: screen.id)
                                    LayoutGlyph(kind: rule.kind, count: rule.limit).frame(width: 44, height: 29)
                                    Text("\(rule.kind.label) · \(rule.limit) 格")
                                }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                            }
                        case 1: PermissionRow(engine: engine)
                        case 2: GuidePractice()
                        case 3:
                            ShortcutSettings(engine: engine, keys: keys)
                            if engine.workspaces.isEmpty {
                                Button("试用「单屏会议」示例　⌃⌥1") { session.tested = "恢复「单屏会议」示例" }
                                    .keyboardShortcut("1", modifiers: [.control, .option])
                            }
                            if !session.tested.isEmpty {
                                Label("已触发　" + session.tested, systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        default:
                            ForEach(engine.displays) { screen in
                                RulePicker(
                                    screen: screen,
                                    rule: Binding(
                                        get: { rules[screen.id] ?? engine.rule(for: screen.id) },
                                        set: { rules[screen.id] = $0 }))
                            }
                            Menu("不平铺的 App") {
                                ForEach(Array(Set(engine.windows.map(\.app)).union(excluded)).sorted(), id: \.self) {
                                    app in
                                    Button {
                                        if excluded.contains(app) { excluded.remove(app) } else { excluded.insert(app) }
                                    } label: {
                                        let name = engine.windows.first { $0.app == app }?.name ?? app
                                        if excluded.contains(app) {
                                            Label(name, systemImage: "checkmark")
                                        } else {
                                            Text(name)
                                        }
                                    }
                                }
                            }.fixedSize()
                            TextField("另存为工作区（可选）", text: $saveName).textFieldStyle(.roundedBorder)
                            if !engine.trusted { PermissionRow(engine: engine) }
                            if !note.isEmpty { Text(note).foregroundStyle(.orange) }
                        }
                    }.padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            HStack {
                Button("稍后再看", action: close).buttonStyle(.plain)
                Spacer()
                HStack(spacing: 5) {
                    ForEach(0..<5, id: \.self) { i in
                        Capsule().fill(i == session.page ? Color.accentColor : Color.secondary.opacity(0.4))
                            .frame(width: i == session.page ? 17 : 6, height: 6)
                    }
                }.accessibilityHidden(true)
                Spacer()
                if session.page > 0 { Button("上一步") { session.page -= 1 } }
                if session.page < 4 {
                    Button("下一步") { session.page += 1 }.buttonStyle(.borderedProminent)
                } else {
                    Button("整理我的工作区", action: finish).buttonStyle(.borderedProminent).disabled(
                        !engine.trusted || !engine.unresolvedDisplays.isEmpty)
                }
            }.padding(16).background(.bar)
        }.frame(minWidth: 635, minHeight: 435)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: session.page)
            .onAppear {
                if !initialized {
                    initialized = true
                    excluded = engine.excluded
                }
            }
    }

    private func finish() {
        let name = saveName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.isEmpty || !engine.workspaces.contains(where: { $0.name == name }) else {
            note = "这个工作区名称已经使用，请换一个名称。"
            return
        }
        guard engine.finishGuide(rules: rules, exclusions: excluded, enableDefaults: newInstall) else {
            note = engine.status
            return
        }
        if !name.isEmpty {
            engine.save(name)
            guard engine.workspaces.contains(where: { $0.name == name }) else {
                note = engine.status
                return
            }
        }
        session.finish()
        close()
    }
}

private struct GuidePractice: View {
    @PanelState private var moved = false
    @PanelState private var showBrowser = true
    @PanelState private var target = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let browser = "com.apple.Safari"
    private let notes = "com.apple.Notes"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 22) {
                VStack {
                    HStack(spacing: 4) {
                        sampleCell("com.microsoft.VSCode")
                        if !moved { sampleCell(browser).draggable("light-screen-demo-window") }
                    }.padding(5).frame(maxWidth: .infinity).frame(height: 96).modifier(
                        MonitorFrame(laptop: true))
                    Text("内建屏").font(.caption).padding(.top, 7)
                }
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                VStack {
                    Button {
                        if moved { showBrowser.toggle() } else { move() }
                    } label: {
                        HStack(spacing: 4) {
                            sampleCell(moved && showBrowser ? browser : notes)
                                .overlay(alignment: .bottomTrailing) {
                                    if moved {
                                        Text("共 2 个窗口").font(.system(size: 9)).padding(3).background(
                                            .regularMaterial, in: Capsule()
                                        ).padding(3)
                                    }
                                }
                            VStack(spacing: 3) {
                                sampleCell("com.apple.MobileSMS")
                                sampleCell("com.apple.Calendar")
                            }.frame(width: 46)
                        }.padding(5).frame(maxWidth: .infinity).frame(height: 96)
                            .background(
                                Color.accentColor.opacity(target ? 0.32 : 0.13),
                                in: RoundedRectangle(cornerRadius: 9)
                            )
                            .modifier(MonitorFrame(laptop: false))
                    }.buttonStyle(.plain)
                        .dropDestination(for: String.self) { items, _ in
                            guard items.contains("light-screen-demo-window") else { return false }
                            move()
                            return true
                        } isTargeted: {
                            target = $0
                        }
                    Text("横向外接屏").font(.caption).padding(.top, 7)
                }
                VStack {
                    VStack(spacing: 4) {
                        ForEach(0..<2, id: \.self) { _ in RoundedRectangle(cornerRadius: 4).fill(.quaternary) }
                    }.padding(5).frame(width: 66, height: 112).modifier(MonitorFrame(laptop: false))
                    Text("竖向外接屏").font(.caption).padding(.top, 7)
                }
            }.padding(20).background(
                LinearGradient(
                    colors: [Color.secondary.opacity(0.10), Color.accentColor.opacity(0.13)],
                    startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Text(moved ? "Safari 和备忘录现在共用一个位置。" : "这里仅使用示例窗口。").foregroundStyle(.secondary)
                Spacer()
                Button(moved ? "重新练习" : "演示移入") { if moved { moved = false } else { move() } }
            }
        }
    }
    private func sampleCell(_ app: String) -> some View {
        ApplicationIcon(
            app: app, size: app == "com.apple.Calendar" || app == "com.apple.MobileSMS" ? 22 : 30
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(
            .quaternary, in: RoundedRectangle(cornerRadius: 4))
    }
    private func move() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            moved = true
            showBrowser = true
        }
    }
}

private struct MonitorFrame: ViewModifier {
    let laptop: Bool
    func body(content: Content) -> some View {
        content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.7), lineWidth: 2)
            }
            .overlay(alignment: .bottom) {
                if laptop {
                    Capsule().fill(.secondary).frame(height: 3).offset(y: 3)
                } else {
                    VStack(spacing: 0) {
                        Rectangle().frame(width: 9, height: 5)
                        Capsule().frame(width: 38, height: 2)
                    }
                    .foregroundStyle(.secondary).offset(y: 7)
                }
            }
    }
}
