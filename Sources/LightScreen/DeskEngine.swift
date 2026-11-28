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
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.lastPermission != self.system.trusted || self.readDisplays() != self.lastTopology {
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
    func rule(for id: String) -> TileRule { state.rules[id] ?? TileRule() }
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
        if value {
            refresh()
            if activeID == nil, slots.isEmpty { arrangeAllNew() } else { applyLayout() }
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
        if included { _ = change { $0.excluded.remove(app) } } else { _ = change { $0.excluded.insert(app) } }
        if autoTile, trusted { applyLayout() }
    }
    func setRule(_ rule: TileRule, for id: String) {
        let value = TileRule(kind: rule.kind, limit: min(4, max(1, rule.limit)))
        guard change({ $0.rules[id] = value }) else { return }
        if ready() {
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
        for window in eligible {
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
        begin(workspace, previous: ids)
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
        if activeID == id { begin(workspaces[i], previous: ids) }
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

    private func begin(_ workspace: Workspace, previous: [Int: UInt32]) {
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
        guard let id = screenID else { return }
        arrangeScreen(id)
        baseline = liveIndex
    }
    private func arrangeAllNew() { for d in displays { arrangeScreen(d.id) } }

    private func arrangeScreen(_ id: String) {
        guard let screen = displays.first(where: { $0.id == id }) else { return }
        let ordered = eligible.filter { LayoutPlanner.display(for: $0.frame, in: displays)?.id == id }
        let frames = LayoutPlanner.tiles(rule(for: id), count: ordered.count, in: screen.visible)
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
        for (window, frame) in zip(ordered, frames) {
            ignoredExtras.remove(window.id)
            bindings[slots.count] = window.id
            slots.append(Slot(app: window.app, name: window.name, placement: LayoutPlanner.capture(frame, on: screen)))
        }
        ignoredExtras.formUnion(ordered.dropFirst(frames.count).map(\.id))
        let failures = applyLayout(explicit: true, onlyScreens: [id])
        status = failures.isEmpty ? "已整理「" + screen.name + "」" : "窗口尺寸受限：" + failures.sorted().joined(separator: "、")
    }

    private func matchSlots() -> [Int: UInt32] {
        LayoutPlanner.match(
            slots: slots, windows: eligible.filter { !ignoredExtras.contains($0.id) }, previous: bindings,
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
            let indices = slots.indices.filter {
                slots[$0].placement.displayID == screen.id && !excluded.contains(slots[$0].app)
            }
            let matched = indices.compactMap { bindings[$0] }
            let extras = eligible.filter {
                !ignoredExtras.contains($0.id) && !bindings.values.contains($0.id)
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
                let actual = system.move(id, to: target)
                lastWrites[id] = (actual ?? win.frame, Date())
                if let actual {
                    if let idx = windows.firstIndex(where: { $0.id == id }) {
                        windows[idx] = LiveWindow(id: id, app: win.app, name: win.name, frame: actual)
                    }
                }
                if actual.map({ Self.close($0, target) }) != true { failures.insert(win.name) }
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
        case .topology, .wake:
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
        if followDisplays, let id = defaultWorkspace(for: displays.map(\.id)), comboChanged || !wasTrusted {
            restore(id)
        } else if !comboChanged, let id = activeID, wasTrusted {
            restore(id)
        } else {
            _ = change { $0.activeID = nil }
            resetWorking()
            if comboChanged { status = "当前屏幕组合可保存为工作区" } else { status = "已获授权，可保存当前布局" }
        }
    }

    func rescan(newSpace: Bool = false) {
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
            resetWorking()
            if let workspace = workspaces.first(where: { $0.id == activeID }) {
                slots = workspace.slots
                bindings = matchSlots()
                pendingSlots = Set(slots.indices).subtracting(bindings.keys)
                ignoredExtras = Set(windows.map(\.id)).subtracting(bindings.values)
            }
            return
        }
        let added = Set(live.keys).subtracting(old.keys)
        let removed = Set(old.keys).subtracting(live.keys)
        ignoredExtras.subtract(removed)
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
        if !changed.isEmpty, added.isEmpty, removed.isEmpty, remember, Date() >= suspendLearningUntil {
            rememberMoves(changed)
        }
        guard !added.isEmpty || !removed.isEmpty else { return }
        var affected = Set(
            (added.compactMap { live[$0] } + removed.compactMap { old[$0] }).compactMap {
                LayoutPlanner.display(for: $0.frame, in: displays)?.id
            })
        let oldBindings = bindings
        if remember, !added.isEmpty { recallNew(added) }
        bindings = matchSlots()
        for (index, id) in oldBindings.merging(bindings, uniquingKeysWith: { _, new in new })
        where added.contains(id) || removed.contains(id) {
            if slots.indices.contains(index) { affected.insert(slots[index].placement.displayID) }
        }
        let missingBefore = Set(oldBindings.values)
        let lateTarget = !Set(bindings.values).subtracting(missingBefore).isDisjoint(with: added)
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
