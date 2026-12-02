import AppKit
import Combine

final class DeskEngine: ObservableObject {
    @Published private(set) var state = DeskState()
    @Published private(set) var displays: [DisplayInfo] = []
    @Published private(set) var windows: [LiveWindow] = []
    @Published private(set) var trusted = false
    @Published private(set) var status = "请先保存常用布局。"
    @Published private(set) var frontApp: String?
    @Published var screenID: String?
    var autoTile: Bool { state.autoTile }
    var followDisplays: Bool { state.followDisplays }
    var remember: Bool { state.remember }
    var excluded: Set<String> { state.excluded }
    var activeID: UUID? { state.activeID }
    var workspaces: [Workspace] { state.workspaces }
    var displayRoles: [String: String] { state.displayRoles }
    var unresolvedDisplays: [DisplayInfo] { displays.filter { $0.id.hasPrefix("ambiguous:") } }

    let system: WindowAccess
    let store: StateStore
    private var canWrite = true
    private var launchedUntil: [String: Date] = [:]
    private var started = false
    private var eventTask: DispatchWorkItem?
    private var topologyTask: DispatchWorkItem?
    private var timer: Timer?
    private var lastPermission = false
    private var wakePending = false
    private var checkAllGeometry = false
    private var lastTopology: [DisplayInfo] = []
    private var aliases: [String: String] = [:]
    // The baseline below is independent of UI refreshes and of mutable, on-screen geometry.
    private var baseline: [UInt32: LiveWindow] = [:]
    private var slots: [Slot] = []
    private var bindings: [Int: UInt32] = [:]
    private var workspaceBindings: [UUID: [Int: UInt32]] = [:]
    private var ignoredExtras: Set<UInt32> = []
    private var changedGeometry: Set<UInt32> = []
    private var lastWrites: [UInt32: (CGRect, Date)] = [:]
    @Published private(set) var boards: [String: ScreenTiles] = [:]
    @Published private(set) var dragPreview: DragPreview?
    @Published private(set) var dividerHint: String?
    @Published private(set) var sizeNotices: [SizeNotice] = []
    private var minima: [UInt32: CGSize] = [:]
    private var floating: Set<UInt32> = []
    private var drag: (window: LiveWindow, screen: String, start: CGPoint)?
    private var temporarySingle: Set<String> = []
    private var lastScan = Date.distantPast

    init(system: WindowAccess = NativeSystem(), store: StateStore = StateStore()) {
        self.system = system
        self.store = store
        do { state = try store.load() } catch {
            canWrite = false
            status = "配置读取失败，已保留原文件。请检查 " + store.file.path
        }
    }

    deinit {
        timer?.invalidate()
        eventTask?.cancel()
        topologyTask?.cancel()
    }

    func start() {
        guard !started else { return }
        started = true
        refresh()
        lastPermission = trusted
        lastTopology = displays
        baseline = liveIndex
        slots = state.memories[combo] ?? []
        system.start { [weak self] event in self?.receive(event) }
        if canWrite, trusted, followDisplays, let id = defaultWorkspace(for: displays.map(\.id)) {
            restore(id)
        } else if let id = activeID, let workspace = workspaces.first(where: { $0.id == id }),
            Set(workspace.displayIDs).isSubset(of: Set(displays.map(\.id)))
        {
            slots = workspace.slots
            bindings = matchSlots()
            pendingSlots = Set(slots.indices).subtracting(bindings.keys)
            ignoredExtras = Set(windows.map(\.id)).subtracting(bindings.values)
        }
        if let id = activeID, let saved = workspaces.first(where: { $0.id == id }),
            !Set(saved.displayIDs).isSubset(of: Set(displays.map(\.id)))
        {
            _ = change { $0.activeID = nil }
            resetWorking()
        }
        if autoTile, trusted, canWrite, unresolvedDisplays.isEmpty {
            if activeID == nil {
                bindings = matchSlots()
                for s in displays {
                    boards[s.id] = seedBoard(on: s)
                    renderBoard(on: s)
                }
            } else {
                adoptSavedStacks()
            }
        }
        baseline = liveIndex
        system.setHoverEnabled(state.hoverFocus == true)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.lastPermission != self.system.trusted {
                self.permissionChangedIfNeeded()
            } else if self.readDisplays() != self.lastTopology {
                self.receive(.topology)
            } else if self.trusted, self.autoTile || self.remember || self.activeID != nil,
                Date().timeIntervalSince(self.lastScan) >= 8
            {
                self.lastScan = Date()
                if self.system.inventoryChanged() {
                    self.checkAllGeometry = true
                    self.receive(.windows)
                }
            }
        }
    }

    func requestAccess() { system.requestAccess() }

    private static func key(_ ids: [String]) -> String { ids.sorted().joined(separator: "|") }
    private var combo: String { Self.key(displays.map(\.id)) }
    private var liveIndex: [UInt32: LiveWindow] { Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) }) }
    private var eligible: [LiveWindow] { windows.filter { !excluded.contains($0.app) } }
    func rule(for id: String) -> TileRule {
        state.rules[id] ?? displays.first(where: { $0.id == id }).map(TileRule.recommended) ?? TileRule()
    }
    func setHover(_ value: Bool) {
        if change({ $0.hoverFocus = value }) { system.setHoverEnabled(value) }
    }
    func setCommandKey(_ shortcut: Shortcut?, for command: AppCommand) {
        _ = change { s in
            var keys = s.commandKeys ?? [:]
            keys[command.rawValue] = shortcut
            s.commandKeys = keys
        }
    }
    func unmute(_ app: String) { _ = change { $0.mutedSizeAlerts?.remove(app) } }
    func permissionChangedIfNeeded() {
        if system.trusted != lastPermission { handleTopology(resetAliases: false) }
    }
    @discardableResult func finishGuide(rules: [String: TileRule], exclusions: Set<String>, enableDefaults: Bool)
        -> Bool
    {
        guard ready(), !displays.isEmpty, unresolvedDisplays.isEmpty,
            change({ s in
                s.rules.merge(rules) { _, new in new }
                s.excluded = exclusions
                s.autoTile = true
                if enableDefaults { s.followDisplays = true }
            })
        else { return false }
        refresh()
        arrangeAllNew()
        baseline = liveIndex
        return true
    }
    func defaultWorkspace(for ids: [String]) -> UUID? { state.bindings[Self.key(ids)] }

    private func readDisplays() -> [DisplayInfo] {
        system.displays().map { raw in
            guard let id = aliases[raw.id] else { return raw }
            return DisplayInfo(
                id: id, name: state.displayRoles[id] ?? raw.name, frame: raw.frame, visible: raw.visible,
                isBuiltin: raw.isBuiltin)
        }.sorted { $0.id < $1.id }
    }

    func refresh() {
        let screens = readDisplays()
        if displays != screens { displays = screens }
        let allowed = system.trusted
        if trusted != allowed { trusted = allowed }
        if !allowed {
            if !sizeNotices.isEmpty { sizeNotices = [] }
            dragPreview = nil
            dividerHint = nil
        }
        let observed = allowed ? system.windows() : []
        if observed != windows { windows = observed }
        if let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, app != Bundle.main.bundleIdentifier,
            app != frontApp
        {
            frontApp = app
        }
        if !displays.contains(where: { $0.id == screenID }) { screenID = displays.first?.id }
        lastScan = Date()
    }

    @discardableResult private func change(_ edit: (inout DeskState) -> Void) -> Bool {
        guard canWrite else { return false }
        var next = state
        edit(&next)
        guard next != state else { return true }
        do {
            try store.save(next)
            state = next
            return true
        } catch {
            status = "保存失败：" + error.localizedDescription
            return false
        }
    }

    func setAuto(_ value: Bool) {
        guard !value || ready() else { return }
        guard change({ $0.autoTile = value }) else { return }
        if !value {
            drag = nil
            dragPreview = nil
            boards = [:]
            sizeNotices = []
        }
        if value {
            refresh()
            guard unresolvedDisplays.isEmpty else {
                status = "请先辨认当前显示器"
                return
            }
            if activeID == nil {
                bindings = matchSlots()
                for s in displays {
                    boards[s.id] = seedBoard(on: s)
                    renderBoard(on: s)
                }
            } else {
                applyLayout()
                adoptSavedStacks()
            }
            baseline = liveIndex
        }
    }
    func setFollow(_ value: Bool) {
        guard !value || ready() else { return }
        guard change({ $0.followDisplays = value }) else { return }
        if value, let id = defaultWorkspace(for: displays.map(\.id)) { restore(id) }
    }
    func setRemember(_ value: Bool) { _ = change { $0.remember = value } }
    func setIncluded(_ app: String, _ included: Bool) {
        guard
            change({ s in
                if included { s.excluded.remove(app) } else { s.excluded.insert(app) }
            })
        else { return }
        if !included {
            sizeNotices.removeAll { $0.app == app }
            for screen in displays where boards[screen.id] != nil {
                removeFromBoard(Set(windows.filter { $0.app == app }.map(\.id)), on: screen)
            }
        }
        if autoTile, trusted {
            if included {
                for w in eligible where w.app == app {
                    if let screen = LayoutPlanner.display(for: w.frame, in: displays) {
                        addToBoard(w, on: screen, newlyOpened: true)
                    }
                }
            } else {
                applyLayout()
            }
        }
    }
    func setRule(_ rule: TileRule, for id: String) {
        let value = TileRule(kind: rule.kind, limit: min(4, max(1, rule.limit)))
        guard change({ $0.rules[id] = value }) else { return }
        if ready(), unresolvedDisplays.isEmpty {
            temporarySingle.remove(id)
            refresh()
            arrangeScreen(id)
            baseline = liveIndex
        }
    }

    func identify(_ rawID: String, as savedID: String?) {
        guard let raw = unresolvedDisplays.first(where: { $0.id == rawID }) else { return }
        let id = savedID ?? ("role:" + UUID().uuidString)
        guard !displays.contains(where: { $0.id == id }) else {
            status = "此屏幕已被使用"
            return
        }
        guard change({ $0.displayRoles[id] = $0.displayRoles[id] ?? raw.name }) else { return }
        aliases[rawID] = id
        handleTopology(resetAliases: false)
    }

    private func ready() -> Bool {
        guard canWrite else { return false }
        guard system.trusted else {
            status = "请在系统设置中允许「\(appDisplayName)」控制应用窗口"
            return false
        }
        return true
    }
    private func matchedName(_ value: String, excluding id: UUID? = nil) -> String? {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !workspaces.contains(where: { $0.id != id && $0.name == name }) else {
            status = "请输入尚未使用的工作区名称"
            return nil
        }
        return name
    }

    // Retain window identities during this process, never record titles or document names.
    private func snapshot(allowedScreens: Set<String>?) -> ([Slot], [Int: UInt32]) {
        var result: [Slot] = []
        var ids: [Int: UInt32] = [:]
        for window in eligible where !floating.contains(window.id) {
            guard let screen = LayoutPlanner.display(for: window.frame, in: displays),
                allowedScreens?.contains(screen.id) ?? true
            else { continue }
            ids[result.count] = window.id
            result.append(
                Slot(app: window.app, name: window.name, placement: LayoutPlanner.capture(window.frame, on: screen)))
        }
        return (result, ids)
    }

    func save(_ rawName: String) {
        guard ready(), let name = matchedName(rawName) else { return }
        refresh()
        guard !displays.isEmpty, unresolvedDisplays.isEmpty else {
            status = "请先辨认当前显示器"
            return
        }
        let (captured, ids) = snapshot(allowedScreens: nil)
        guard !captured.isEmpty else {
            status = "当前桌面没有可保存的普通窗口"
            return
        }
        let workspace = Workspace(name: name, displayIDs: displays.map(\.id), slots: captured, rules: rulesForScreens())
        guard
            change({ s in
                s.workspaces.append(workspace)
                s.activeID = workspace.id
                for d in displays { s.displayRoles[d.id] = d.name }
                if s.bindings[combo] == nil { s.bindings[combo] = workspace.id }
            })
        else { return }
        begin(workspace, previous: ids, restoring: false)
        status = "已保存「" + name + "」"
    }

    private func rulesForScreens() -> [String: TileRule] {
        Dictionary(uniqueKeysWithValues: displays.map { ($0.id, rule(for: $0.id)) })
    }

    func update(_ id: UUID) {
        guard ready(), let i = workspaces.firstIndex(where: { $0.id == id }) else { return }
        refresh()
        let screens = Set(workspaces[i].displayIDs)
        guard screens.isSubset(of: Set(displays.map(\.id))) else {
            status = "请接齐该工作区的显示器再更新"
            return
        }
        let (capture, ids) = snapshot(allowedScreens: screens)
        guard !capture.isEmpty else {
            status = "当前没有可更新的窗口"
            return
        }
        guard
            change({ s in
                s.workspaces[i].slots = capture
                s.workspaces[i].rules = rulesForScreens().filter { screens.contains($0.key) }
                s.workspaces[i].launchApps.formIntersection(capture.map(\.app))
            })
        else { return }
        workspaceBindings[id] = ids
        if activeID == id {
            begin(workspaces[i], previous: ids, restoring: false)
        }
        status = "已更新「" + workspaces[i].name + "」"
    }

    func rename(_ id: UUID, to value: String) {
        guard let i = workspaces.firstIndex(where: { $0.id == id }), let name = matchedName(value, excluding: id) else {
            return
        }
        _ = change { $0.workspaces[i].name = name }
    }
    func delete(_ id: UUID) {
        let current = activeID == id
        guard
            change({ s in
                s.workspaces.removeAll { $0.id == id }
                s.bindings = s.bindings.filter { $0.value != id }
                if current { s.activeID = nil }
            })
        else { return }
        workspaceBindings.removeValue(forKey: id)
        if current { resetWorking() }
    }
    func bindDefault(_ id: UUID) {
        guard let workspace = workspaces.first(where: { $0.id == id }) else { return }
        if change({ $0.bindings[Self.key(workspace.displayIDs)] = id }) { status = "已设为此屏幕组合的默认工作区" }
    }
    func setLaunchApps(_ apps: Set<String>, for id: UUID) {
        guard let i = workspaces.firstIndex(where: { $0.id == id }) else { return }
        _ = change { $0.workspaces[i].launchApps = apps.intersection($0.workspaces[i].slots.map(\.app)) }
    }
    func setShortcut(_ shortcut: Shortcut?, for id: UUID) {
        guard let i = workspaces.firstIndex(where: { $0.id == id }) else { return }
        if let shortcut, workspaces.contains(where: { $0.id != id && $0.shortcut == shortcut }) {
            status = "该快捷键已被另一个工作区使用"
            return
        }
        _ = change { $0.workspaces[i].shortcut = shortcut }
    }

    private func begin(_ workspace: Workspace, previous: [Int: UInt32], restoring: Bool = true) {
        if restoring {
            boards = [:]
            temporarySingle.removeAll()
            floating.removeAll()
            sizeNotices = []
        }
        slots = workspace.slots
        bindings = LayoutPlanner.match(slots: slots, windows: eligible, previous: previous, displays: displays)
        pendingSlots = Set(slots.indices).subtracting(bindings.keys)
        workspaceBindings[workspace.id] = bindings
        ignoredExtras = Set(windows.map(\.id)).subtracting(bindings.values)
        baseline = liveIndex
        changedGeometry.removeAll()
    }

    func restore(_ id: UUID) {
        guard ready(), let workspace = workspaces.first(where: { $0.id == id }) else { return }
        refresh()
        guard unresolvedDisplays.isEmpty else {
            status = "请先辨认当前显示器"
            return
        }
        guard Set(workspace.displayIDs).isSubset(of: Set(displays.map(\.id))) else {
            status = "请接上「" + workspace.name + "」需要的显示器"
            return
        }
        guard
            change({ s in
                s.activeID = id
                for (screen, rule) in workspace.rules { s.rules[screen] = rule }
            })
        else { return }
        begin(workspace, previous: workspaceBindings[id] ?? [:])
        let misses = applyLayout(explicit: true)
        if autoTile { adoptSavedStacks() }
        for i in bindings.keys.sorted().reversed() { if let window = bindings[i] { system.raise(window) } }
        for app in workspace.launchApps where !system.isRunning(app) {
            launchedUntil[app] = Date().addingTimeInterval(90)
            system.launch(app)
        }
        baseline = liveIndex
        let waiting = workspace.slots.count - bindings.count
        var message = "已恢复「" + workspace.name + "」"
        if waiting > 0 { message += "，另有 \(waiting) 个窗口待打开或未能识别" }
        if !misses.isEmpty { message += "；部分窗口受限：" + misses.sorted().joined(separator: "、") }
        status = message
    }

    private func resetWorking() {
        boards = [:]
        temporarySingle.removeAll()
        slots = remember ? state.memories[combo] ?? [] : []
        bindings = [:]
        ignoredExtras = []
        changedGeometry = []
        pendingSlots = []
        baseline = liveIndex
    }
    func tileNow() {
        guard ready() else { return }
        refresh()
        guard let id = screenID, unresolvedDisplays.isEmpty else { return }
        arrangeScreen(id)
        baseline = liveIndex
    }
    private func arrangeAllNew() { for d in displays { arrangeScreen(d.id) } }

    private func arrangeScreen(_ id: String) {
        guard let screen = displays.first(where: { $0.id == id }) else { return }
        let ordered = eligible.filter { LayoutPlanner.display(for: $0.frame, in: displays)?.id == id }
        var board = ScreenTiles()
        for window in ordered {
            board.add(window.id, rule: rule(for: id), bounds: screen.visible)
        }
        let rank = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1.id, $0) })
        for i in board.cells.indices { board.cells[i].members.sort { rank[$0, default: 0] < rank[$1, default: 0] } }
        if let front = ordered.first { board.promote(front.id) }
        floating.subtract(ordered.map(\.id))
        ignoredExtras.subtract(ordered.map(\.id))
        let previous = bindings
        var keptPending = Set<Int>()
        var kept: [Slot] = []
        var next: [Int: UInt32] = [:]
        for i in slots.indices where slots[i].placement.displayID != id {
            if pendingSlots.contains(i) { keptPending.insert(kept.count) }
            next[kept.count] = previous[i]
            kept.append(slots[i])
        }
        slots = kept
        pendingSlots = keptPending
        bindings = next
        boards[id] = board
        status = "已整理「" + screen.name + "」"
        renderBoard(on: screen)
    }

    private func matchSlots() -> [Int: UInt32] {
        LayoutPlanner.match(
            slots: slots, windows: eligible.filter { !ignoredExtras.contains($0.id) && !floating.contains($0.id) },
            previous: bindings,
            displays: displays)
    }
    @discardableResult private func applyLayout(
        explicit: Bool = false, onlyScreens: Set<String>? = nil, onlyWindows: Set<UInt32>? = nil
    ) -> Set<String> {
        guard trusted, canWrite else { return [] }
        bindings = matchSlots()
        var failures: Set<String> = []
        let live = liveIndex
        for screen in displays where onlyScreens?.contains(screen.id) ?? true {
            if boards[screen.id] != nil, autoTile {
                renderBoard(on: screen)
                continue
            }
            let indices = slots.indices.filter {
                slots[$0].placement.displayID == screen.id && !excluded.contains(slots[$0].app)
            }
            let matched = indices.compactMap { bindings[$0] }
            let extras = eligible.filter {
                !floating.contains($0.id) && !ignoredExtras.contains($0.id) && !bindings.values.contains($0.id)
                    && LayoutPlanner.display(for: $0.frame, in: displays)?.id == screen.id
            }.sorted { $0.id < $1.id }
            var targets: [(UInt32, CGRect)] = []
            if autoTile, !extras.isEmpty, matched.count < rule(for: screen.id).limit {
                let ids = matched + extras.map(\.id)
                targets = Array(
                    zip(ids, LayoutPlanner.tiles(rule(for: screen.id), count: ids.count, in: screen.visible)))
            } else {
                let rects = indices.map { LayoutPlanner.resolve(slots[$0].placement, on: displays) ?? .null }
                let occupied = Set(indices.indices.filter { bindings[indices[$0]] != nil })
                let frames =
                    autoTile && !explicit
                    ? LayoutPlanner.reflow(rects, occupied: occupied)
                    : Dictionary(uniqueKeysWithValues: occupied.map { ($0, rects[$0]) })
                for (local, frame) in frames {
                    if let id = bindings[indices[local]], !frame.isNull { targets.append((id, frame)) }
                }
            }
            for (id, target) in targets where onlyWindows?.contains(id) ?? true {
                guard let win = live[id], !Self.close(win.frame, target) else { continue }
                let actual = writeFrame(target, for: win)
                if let actual, actual.width > target.width + 2 || actual.height > target.height + 2 {
                    minima[id] = CGSize(
                        width: actual.width > target.width + 2 ? actual.width : 0,
                        height: actual.height > target.height + 2 ? actual.height : 0)
                }
                if actual.map({ Self.close($0, target) }) != true { failures.insert(win.name) }
            }
            if autoTile, onlyWindows == nil, targets.contains(where: { minima[$0.0] != nil }) {
                boards[screen.id] = seedBoard(on: screen)
                renderBoard(on: screen)
            }
        }
        pendingSlots.subtract(bindings.keys)
        if !failures.isEmpty { status = "未能完全归位：" + failures.sorted().joined(separator: "、") }
        return failures
    }

    static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2
            && abs(a.height - b.height) <= 2
    }

    // Each debounce cancels the previous queued snapshot; events from an old display set never write memory.
    func receive(_ event: SystemEvent) {
        switch event {
        case .pointerDown(let id, let point):
            guard trusted, autoTile, let w = liveIndex[id], !excluded.contains(w.app),
                let s = LayoutPlanner.display(for: w.frame, in: displays)
            else { return }
            drag = (w, s.id, point)
            dividerHint = nil
        case .pointerDrag(let point): trackDrag(point, released: false)
        case .pointerUp(let point): trackDrag(point, released: true)
        case .hover(let id):
            if trusted, state.hoverFocus == true, liveIndex[id].map({ !excluded.contains($0.app) }) == true,
                windows.first(where: { $0.app == frontApp })?.id != id
            {
                focusWindow(id)
            }
        case .topology, .wake:
            drag = nil
            dragPreview = nil
            if case .wake = event { wakePending = true }
            eventTask?.cancel()
            changedGeometry.removeAll()
            topologyTask?.cancel()
            let task = DispatchWorkItem { [weak self] in self?.handleTopology(resetAliases: true) }
            topologyTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: task)
        case .space:
            eventTask?.cancel()
            changedGeometry.removeAll()
            scheduleScan(after: 0.4, newSpace: true)
        case .geometry(let id):
            if let id { changedGeometry.insert(id) }
            scheduleScan(after: 0.23)
        case .activation, .windows:
            scheduleScan(after: 0.16)
        }
    }

    private var pendingSpace = false
    private var suspendLearningUntil = Date.distantPast
    private func scheduleScan(after delay: TimeInterval, newSpace: Bool = false) {
        guard topologyTask == nil else { return }
        pendingSpace = pendingSpace || newSpace
        eventTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let space = self.pendingSpace
            self.pendingSpace = false
            self.rescan(newSpace: space)
        }
        eventTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    func handleTopology(resetAliases: Bool = true) {
        topologyTask = nil
        pendingSpace = false
        let previous = lastTopology
        drag = nil
        dragPreview = nil
        let before = baseline
        let wasTrusted = lastPermission
        let waking = wakePending
        wakePending = false
        if resetAliases {
            let raw = system.displays()
            if Set(raw.map(\.id)) != Set(previous.map { d in aliases.first(where: { $0.value == d.id })?.key ?? d.id })
            {
                aliases = [:]
            }
        }
        refresh()
        lastPermission = trusted
        lastTopology = displays
        suspendLearningUntil = Date().addingTimeInterval(0.8)
        lastWrites = [:]
        changedGeometry = []
        if !trusted {
            drag = nil
            dragPreview = nil
            sizeNotices = []
            baseline = [:]
            status = "等待窗口控制授权"
            return
        }
        if displays.isEmpty {
            baseline = [:]
            return
        }
        if !unresolvedDisplays.isEmpty {
            status = "请在设置中辨认同型号显示器"
            resetWorking()
            return
        }
        if previous == displays && wasTrusted {
            if waking, followDisplays, let current = activeID { restore(current) }
            baseline = liveIndex
            return
        }
        let comboChanged = Set(previous.map(\.id)) != Set(displays.map(\.id))
        if comboChanged || previous != displays {
            floating.removeAll()
            sizeNotices = []
            temporarySingle.removeAll()
            boards = [:]
            minima = [:]
        }
        if followDisplays, let id = defaultWorkspace(for: displays.map(\.id)), comboChanged || !wasTrusted {
            restore(id)
        } else if !comboChanged, let id = activeID {
            restore(id)
        } else {
            _ = change { $0.activeID = nil }
            resetWorking()
            if comboChanged { status = "当前屏幕组合可保存为工作区" } else { status = "已获授权，可保存当前布局" }
        }
        if autoTile {
            if comboChanged {
                settleTopology(from: previous, before: before)
            } else if activeID == nil {
                arrangeAllNew()
            }
        }
        baseline = liveIndex
    }

    func rescan(newSpace: Bool = false) {
        guard drag == nil || newSpace else { return }
        guard readDisplays() == lastTopology, system.trusted == lastPermission else {
            receive(.topology)
            return
        }
        let old = baseline
        refresh()
        guard canWrite, trusted, unresolvedDisplays.isEmpty else { return }
        let live = liveIndex
        defer {
            baseline = liveIndex
            changedGeometry.removeAll()
        }
        if newSpace {
            drag = nil
            dragPreview = nil
            floating.removeAll()
            sizeNotices = []
            resetWorking()
            if let workspace = workspaces.first(where: { $0.id == activeID }) {
                slots = workspace.slots
                bindings = matchSlots()
                pendingSlots = Set(slots.indices).subtracting(bindings.keys)
                ignoredExtras = Set(windows.map(\.id)).subtracting(bindings.values)
            }
            if autoTile, activeID == nil { arrangeAllNew() }
            return
        }
        let added = Set(live.keys).subtracting(old.keys)
        let removed = Set(old.keys).subtracting(live.keys)
        ignoredExtras.subtract(removed)
        floating.subtract(removed)
        sizeNotices.removeAll { removed.contains($0.id) }
        for id in removed { minima[id] = nil }
        syncFocus()
        launchedUntil = launchedUntil.filter { $0.value > Date() }
        for id in added {
            guard let win = live[id], launchedUntil.removeValue(forKey: win.app) != nil else { continue }
            if !slots.contains(where: { $0.app == win.app }) { ignoredExtras.insert(id) }
        }
        lastWrites = lastWrites.filter { Date().timeIntervalSince($0.value.1) < 1.5 && live[$0.key] != nil }
        let geometryCandidates = checkAllGeometry ? Set(live.keys) : changedGeometry
        checkAllGeometry = false
        let changed = geometryCandidates.filter { id in
            guard let oldWin = old[id], let win = live[id], !Self.close(oldWin.frame, win.frame),
                !excluded.contains(win.app), !ignoredExtras.contains(id)
            else { return false }
            return lastWrites[id].map { !Self.close($0.0, win.frame) } ?? true
        }
        // Never interpret OS relocation of existing windows during an app/window transition as a drag.
        if !changed.isEmpty, added.isEmpty, removed.isEmpty, Date() >= suspendLearningUntil {
            if autoTile {
                for id in changed {
                    guard let win = live[id], let oldWindow = old[id],
                        let src = LayoutPlanner.display(for: oldWindow.frame, in: displays),
                        let dest = LayoutPlanner.display(for: win.frame, in: displays), src.id != dest.id,
                        boards[dest.id]?.index(of: id) == nil
                    else { continue }
                    let target = seedBoard(on: dest, excluding: [id])
                    removeFromBoard([id], on: src)
                    addToBoard(
                        win, on: dest, newlyOpened: false,
                        target: target.cells.count >= effectiveRule(dest).limit
                            ? target.index(at: CGPoint(x: win.frame.midX, y: win.frame.midY)) : nil)
                }
            }
            if remember { rememberMoves(changed) }
        }
        guard !added.isEmpty || !removed.isEmpty else { return }
        var affected = Set(
            (added.compactMap { live[$0] } + removed.compactMap { old[$0] }).compactMap {
                LayoutPlanner.display(for: $0.frame, in: displays)?.id
            })
        let oldBindings = bindings
        let pendingBefore = pendingSlots
        if remember, !added.isEmpty { recallNew(added) }
        bindings = matchSlots()
        for (index, id) in oldBindings.merging(bindings, uniquingKeysWith: { _, new in new })
        where added.contains(id) || removed.contains(id) {
            if slots.indices.contains(index) { affected.insert(slots[index].placement.displayID) }
        }
        let missingBefore = Set(oldBindings.values)
        let lateTarget = !Set(bindings.values).subtracting(missingBefore).isDisjoint(with: added)
        if autoTile {
            reconcileBoards(added: added, removed: removed, pendingBefore: pendingBefore, affected: &affected)
        }
        if autoTile || (lateTarget && (remember || activeID != nil)) {
            applyLayout(onlyScreens: affected, onlyWindows: autoTile ? nil : added)
        }
    }

    private func recallNew(_ added: Set<UInt32>) {
        guard let remembered = state.memories[combo], !remembered.isEmpty else { return }
        let choices = LayoutPlanner.match(slots: remembered, windows: eligible, previous: [:], displays: displays)
        let existing = matchSlots()
        for (i, id) in choices where added.contains(id) && !ignoredExtras.contains(id) {
            // An app explicitly launched by a workspace has a pending saved place on this activation.
            if let s = existing.first(where: { $0.value == id })?.key {
                if pendingSlots.contains(s) { continue }
                slots[s] = remembered[i]
                bindings[s] = id
            } else {
                bindings[slots.count] = id
                slots.append(remembered[i])
            }
        }
    }

    // Only until a restored window appears; later reopens prefer the user's hand-adjusted memory.
    private var pendingSlots: Set<Int> = []
    private func rememberMoves(_ ids: Set<UInt32>) {
        let current = eligible
        var memory = state.memories[combo] ?? []
        let oldMatches = LayoutPlanner.match(slots: memory, windows: current, previous: [:], displays: displays)
        bindings = matchSlots()
        for win in current where ids.contains(win.id) {
            guard let screen = LayoutPlanner.display(for: win.frame, in: displays) else { continue }
            let slot = Slot(app: win.app, name: win.name, placement: LayoutPlanner.capture(win.frame, on: screen))
            if let key = oldMatches.first(where: { $0.value == win.id })?.key {
                memory[key] = slot
            } else {
                memory.append(slot)
            }
            if let key = bindings.first(where: { $0.value == win.id })?.key {
                slots[key] = slot
            } else {
                bindings[slots.count] = win.id
                slots.append(slot)
            }
        }
        _ = change { $0.memories[combo] = memory }
    }
}

extension DeskEngine {
    private func effectiveRule(_ screen: DisplayInfo) -> TileRule {
        temporarySingle.contains(screen.id) ? TileRule(kind: .grid, limit: 1) : rule(for: screen.id)
    }

    // Read-only previews also cover saved, hand-positioned workspaces and paused tiling.
    func previewCells(on screen: DisplayInfo) -> [TileCell] {
        if autoTile, let board = boards[screen.id] { return board.cells }
        var result: [TileCell] = []
        for win in eligible
        where !floating.contains(win.id) && LayoutPlanner.display(for: win.frame, in: displays)?.id == screen.id {
            if let i = result.firstIndex(where: { Self.close($0.frame, win.frame) }) {
                result[i].members.append(win.id)
            } else {
                result.append(TileCell(members: [win.id], frame: win.frame))
            }
        }
        return result
    }

    private func seedBoard(on screen: DisplayInfo, excluding: Set<UInt32> = []) -> ScreenTiles {
        if let board = boards[screen.id] { return board }
        var board = ScreenTiles()
        // Saved placements can have intentional gaps and asymmetric dividers.
        for i in slots.indices {
            guard let id = bindings[i], slots[i].placement.displayID == screen.id,
                !excluding.contains(id), !floating.contains(id), let win = liveIndex[id], !excluded.contains(win.app),
                let frame = LayoutPlanner.resolve(slots[i].placement, on: displays)
            else { continue }
            if let cell = board.cells.firstIndex(where: { Self.close($0.frame, frame) }) {
                board.cells[cell].members.append(id)
            } else {
                board.cells.append(TileCell(members: [id], frame: frame))
            }
        }
        for w in eligible
        where !excluding.contains(w.id) && !floating.contains(w.id) && !ignoredExtras.contains(w.id)
            && !bindings.values.contains(w.id) && LayoutPlanner.display(for: w.frame, in: displays)?.id == screen.id
        {
            board.add(w.id, rule: effectiveRule(screen), bounds: screen.visible)
        }
        if let id = windows.first(where: { board.ids.contains($0.id) })?.id { board.promote(id) }
        return board
    }

    private func adoptSavedStacks() {
        for screen in displays where boards[screen.id] == nil {
            let board = seedBoard(on: screen)
            if board.cells.contains(where: { $0.members.count > 1 }) { boards[screen.id] = board }
        }
    }

    private func writeFrame(_ target: CGRect, for win: LiveWindow) -> CGRect? {
        guard trusted, system.trusted, canWrite else { return nil }
        if Self.close(win.frame, target) { return win.frame }
        let actual = system.move(win.id, to: target)
        lastWrites[win.id] = (actual ?? win.frame, Date())
        if let actual, let i = windows.firstIndex(where: { $0.id == win.id }) {
            windows[i] = LiveWindow(id: win.id, app: win.app, name: win.name, frame: actual)
        }
        return actual
    }

    private func renderBoard(on screen: DisplayInfo, incoming: LiveWindow? = nil) {
        guard trusted, canWrite, drag == nil || incoming != nil, var board = boards[screen.id] else { return }
        // Each pass learns a larger observed bound or reduces the number of cells. Limit retries
        // even for apps which accept dimensions asynchronously or report inconsistent geometry.
        let attempts = min(12, board.ids.count + board.cells.count + 2)
        let initialFront = windows.first { board.ids.contains($0.id) }?.id
        for _ in 0..<attempts {
            if board.ids.contains(where: { minima[$0] != nil }) {
                let before = board.cells.count
                board.fit(minima: minima, rule: effectiveRule(screen), bounds: screen.visible, front: board.lastFocused)
                if before > board.cells.count { status = "「" + screen.name + "」空间不足，窗口已堆叠" }
            }
            var retry = false
            let targets = board.cells.flatMap { cell in cell.members.map { ($0, cell.frame) } }
            // Try the incoming window before changing its neighbours so floating is non-disruptive.
            let ordered = targets.filter { $0.0 == incoming?.id } + targets.filter { $0.0 != incoming?.id }
            for (id, target) in ordered {
                guard let w = liveIndex[id], !excluded.contains(w.app) else { continue }
                guard let actual = writeFrame(target, for: w) else {
                    status = "未能调整「" + w.name + "」"
                    continue
                }
                let wider = actual.width > target.width + 2
                let taller = actual.height > target.height + 2
                guard wider || taller else { continue }
                let old = minima[id] ?? .zero
                let size = CGSize(
                    width: wider ? max(old.width, actual.width) : old.width,
                    height: taller ? max(old.height, actual.height) : old.height)
                minima[id] = size
                if let incoming, incoming.id == id {
                    if let w = liveIndex[id] { _ = writeFrame(incoming.frame, for: w) }
                    floating.insert(id)
                    board.remove([id], rule: effectiveRule(screen), bounds: screen.visible)
                    if state.mutedSizeAlerts?.contains(w.app) != true, !sizeNotices.contains(where: { $0.id == id }) {
                        sizeNotices.append(SizeNotice(id: id, app: w.app, name: w.name, displayID: screen.id))
                    }
                    retry = true
                    break
                }
                if board.cells.count == 1 {
                    status = "「" + w.name + "」需要更多空间，已将标题栏置于屏幕内"
                } else if size != old {
                    retry = true
                    break
                }
            }
            if !retry { break }
        }
        if boards[screen.id] != board { boards[screen.id] = board }
        // Restore each stack's visible member without activating another application.
        let front = board.lastFocused ?? initialFront
        let stacked = board.cells.filter { $0.members.count > 1 }
        for cell in stacked where front.map(cell.members.contains) != true {
            if let id = cell.members.first { system.raise(id) }
        }
        if let front, let cell = stacked.first(where: { $0.members.contains(front) }), let top = cell.members.first {
            system.raise(top)
        }
    }

    func resolveNotice(_ notice: SizeNotice, single: Bool = false, mute: Bool = false) {
        if mute { _ = change { s in s.mutedSizeAlerts = (s.mutedSizeAlerts ?? []).union([notice.app]) } }
        sizeNotices.removeAll { $0.id == notice.id || (mute && $0.app == notice.app) }
        guard single, trusted, let screen = displays.first(where: { $0.id == notice.displayID }),
            liveIndex[notice.id] != nil
        else { return }
        temporarySingle.insert(screen.id)
        floating.remove(notice.id)
        var ids = seedBoard(on: screen).ids.filter { $0 != notice.id }
        ids.insert(notice.id, at: 0)
        boards[screen.id] = ScreenTiles(cells: [TileCell(members: ids, frame: screen.visible)], lastFocused: notice.id)
        renderBoard(on: screen)
        focusWindow(notice.id)
    }

    private func syncFocus() {
        guard let front = frontApp, let win = windows.first(where: { $0.app == front }) else { return }
        for (screen, var board) in boards where board.index(of: win.id) != nil && board.lastFocused != win.id {
            board.promote(win.id)
            boards[screen] = board
        }
    }

    func focusWindow(_ id: UInt32) {
        guard trusted, system.trusted, liveIndex[id] != nil else { return }
        for (screen, var board) in boards where board.index(of: id) != nil {
            board.promote(id)
            boards[screen] = board
        }
        system.focus(id)
    }

    func cycleStack(on screen: DisplayInfo) {
        guard trusted, system.trusted else { return }
        let cells = previewCells(on: screen)
        let selected = boards[screen.id]?.lastFocused ?? windows.first(where: { $0.app == frontApp })?.id
        let cell =
            cells.first { $0.members.count > 1 && selected.map($0.members.contains) == true }
            ?? cells.first { $0.members.count > 1 }
        guard let cell else { return }
        // Rotate the whole stack so repeated shortcuts visit every window.
        let next = Array(cell.members.dropFirst()) + cell.members.prefix(1)
        guard let id = next.first else { return }
        var board = boards[screen.id] ?? ScreenTiles(cells: cells)
        if let i = board.index(of: id) {
            board.cells[i].members = Array(next)
            board.lastFocused = id
        }
        boards[screen.id] = board
        system.focus(id)
    }

    private func removeFromBoard(_ ids: Set<UInt32>, on screen: DisplayInfo) {
        guard var board = boards[screen.id], !ids.isDisjoint(with: board.ids) else { return }
        board.remove(ids, rule: effectiveRule(screen), bounds: screen.visible)
        boards[screen.id] = board
        renderBoard(on: screen)
    }

    private func addToBoard(
        _ window: LiveWindow, on screen: DisplayInfo, newlyOpened: Bool, target: Int? = nil, batch: Set<UInt32> = []
    ) {
        guard !excluded.contains(window.app), !floating.contains(window.id) else { return }
        let original = seedBoard(on: screen, excluding: batch.union([window.id]))
        var board = original
        board.add(window.id, rule: effectiveRule(screen), bounds: screen.visible, to: target)
        boards[screen.id] = board
        renderBoard(on: screen, incoming: newlyOpened ? window : nil)
        if newlyOpened, floating.contains(window.id) {
            boards[screen.id] = original
            renderBoard(on: screen)
        }
    }

    private func reconcileBoards(
        added: Set<UInt32>, removed: Set<UInt32>, pendingBefore: Set<Int>, affected: inout Set<String>
    ) {
        for s in displays { removeFromBoard(removed, on: s) }
        for id in added.sorted() {
            guard let w = liveIndex[id], !excluded.contains(w.app), !ignoredExtras.contains(id),
                let s = LayoutPlanner.display(for: w.frame, in: displays)
            else { continue }
            if let binding = bindings.first(where: { $0.value == id }), slots.indices.contains(binding.key) {
                let slot = slots[binding.key]
                // Legacy snapshot/remembered placements are handled by the original restore path.
                guard let dest = displays.first(where: { $0.id == slot.placement.displayID }),
                    var board = boards[dest.id],
                    let frame = LayoutPlanner.resolve(slot.placement, on: displays)
                else { continue }
                // Restore an explicit or remembered free-form position without changing the saved snapshot.
                let same = board.cells.firstIndex { Self.close($0.frame, frame) }
                if let same {
                    board.add(id, rule: effectiveRule(dest), bounds: dest.visible, to: same)
                } else if pendingBefore.contains(binding.key) || state.memories[combo]?.contains(slot) == true {
                    board.cells.append(TileCell(members: [id], frame: frame))
                    board.lastFocused = id
                } else {
                    board.add(id, rule: effectiveRule(dest), bounds: dest.visible)
                }
                boards[dest.id] = board
                renderBoard(on: dest, incoming: w)
                affected.remove(dest.id)
            } else {
                addToBoard(w, on: s, newlyOpened: true, batch: added)
                affected.remove(s.id)
            }
        }
    }

    private func settleTopology(from oldDisplays: [DisplayInfo], before: [UInt32: LiveWindow]) {
        let removed = Set(oldDisplays.map(\.id)).subtracting(displays.map(\.id))
        let relocated = Set(
            eligible.compactMap { w -> UInt32? in
                guard !bindings.values.contains(w.id) else { return nil }
                if activeID != nil { return w.id }
                guard let old = before[w.id], let s = LayoutPlanner.display(for: old.frame, in: oldDisplays),
                    removed.contains(s.id)
                else { return nil }
                return w.id
            })
        for screen in displays {
            boards[screen.id] = seedBoard(on: screen, excluding: relocated)
        }
        for id in relocated.sorted() {
            guard let w = liveIndex[id] else { continue }
            func load(_ s: DisplayInfo) -> (Int, Int, String) {
                let count = boards[s.id]?.ids.count ?? 0
                return (count < effectiveRule(s).limit ? 0 : 1, count, s.id)
            }
            let oldScreen = before[id].flatMap { LayoutPlanner.display(for: $0.frame, in: oldDisplays) }
            let survivor = displays.first { $0.id == oldScreen?.id }
            guard let dest = survivor ?? displays.min(by: { load($0) < load($1) }), var board = boards[dest.id] else {
                continue
            }
            let least = board.cells.indices.min { board.cells[$0].members.count < board.cells[$1].members.count }
            board.add(
                w.id, rule: effectiveRule(dest), bounds: dest.visible,
                to: board.cells.count >= effectiveRule(dest).limit ? least : nil)
            ignoredExtras.remove(id)
            boards[dest.id] = board
        }
        for s in displays {
            if let win = activeID.flatMap({ _ in
                slots.indices.compactMap { slots[$0].placement.displayID == s.id ? bindings[$0] : nil }.first
            }) {
                boards[s.id]?.promote(win)
            }
            renderBoard(on: s)
        }
    }

    private func trackDrag(_ point: CGPoint, released: Bool) {
        guard let gesture = drag else { return }
        if released {
            drag = nil
            dragPreview = nil
            dividerHint = nil
        }
        guard autoTile, system.trusted, let actual = system.windowFrame(gesture.window.id),
            let source = displays.first(where: { $0.id == gesture.screen }),
            let dest = displays.first(where: { $0.frame.contains(point) })
        else { return }
        let original = gesture.window.frame
        if released {
            dividerHint = nil
        } else if dest.id == source.id {
            let nearLeft = abs(gesture.start.x - original.minX) <= 7
            let nearRight = abs(gesture.start.x - original.maxX) <= 7
            let resisted = (nearLeft && point.x - actual.minX > 12) || (nearRight && actual.maxX - point.x > 12)
            if resisted, nearLeft || nearRight, abs(point.x - gesture.start.x) > 12 {
                let message = gesture.window.name + " 无法继续变窄"
                if dividerHint != message { dividerHint = message }
            } else if dividerHint != nil {
                dividerHint = nil
            }
        }
        let moved = abs(original.minX - actual.minX) > 2 || abs(original.minY - actual.minY) > 2
        let resized = abs(original.width - actual.width) > 2 || abs(original.height - actual.height) > 2
        if dest.id != source.id, moved, !resized || LayoutPlanner.display(for: actual, in: displays)?.id == dest.id {
            let board = seedBoard(on: dest, excluding: [gesture.window.id])
            // A single occupied position expands to two destinations as the dragged window approaches.
            var target = board.index(at: point)
            var frame = target.map { board.cells[$0].frame } ?? dest.visible
            if board.cells.count < effectiveRule(dest).limit {
                let future = LayoutPlanner.tiles(effectiveRule(dest), count: board.cells.count + 1, in: dest.visible)
                if let empty = future.last, empty.contains(point) {
                    target = nil
                    frame = empty
                }
            }
            if !released {
                dragPreview = DragPreview(displayID: dest.id, frame: frame)
                return
            }
            refresh()
            floating.remove(gesture.window.id)
            ignoredExtras.remove(gesture.window.id)
            boards[source.id] = seedBoard(on: source)
            removeFromBoard([gesture.window.id], on: source)
            addToBoard(gesture.window, on: dest, newlyOpened: false, target: target)
            if remember { rememberMoves([gesture.window.id]) }
            scheduleScan(after: 0.08)
        } else if released {
            if moved || resized {
                refresh()
                if resized, var board = boards[source.id], let i = board.index(of: gesture.window.id) {
                    let old = board.cells[i].frame
                    for j in board.cells.indices {
                        let r = board.cells[j].frame
                        func edge(
                            _ v: CGFloat, _ a: CGFloat, _ b: CGFloat, _ na: CGFloat, _ nb: CGFloat,
                            _ lo: CGFloat, _ hi: CGFloat
                        ) -> CGFloat {
                            if abs(v - lo) < 1 || abs(v - hi) < 1 { return v }
                            if abs(v - a) <= 8 { return v + na - a }
                            if abs(v - b) <= 8 { return v + nb - b }
                            return v
                        }
                        let x0 = edge(
                            r.minX, old.minX, old.maxX, actual.minX, actual.maxX, source.visible.minX,
                            source.visible.maxX)
                        let x1 = edge(
                            r.maxX, old.minX, old.maxX, actual.minX, actual.maxX, source.visible.minX,
                            source.visible.maxX)
                        let y0 = edge(
                            r.minY, old.minY, old.maxY, actual.minY, actual.maxY, source.visible.minY,
                            source.visible.maxY)
                        let y1 = edge(
                            r.maxY, old.minY, old.maxY, actual.minY, actual.maxY, source.visible.minY,
                            source.visible.maxY)
                        if x1 > x0 && y1 > y0 {
                            board.cells[j].frame = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).intersection(
                                source.visible)
                        }
                    }
                    board.lastFocused = gesture.window.id
                    boards[source.id] = board
                    renderBoard(on: source)
                } else if moved, var board = boards[source.id], let i = board.index(of: gesture.window.id) {
                    board.cells[i].frame = actual
                    boards[source.id] = board
                    renderBoard(on: source)
                }
                if remember { rememberMoves([gesture.window.id]) }
            }
            scheduleScan(after: 0.12)
        } else {
            dragPreview = nil
        }
    }
}
