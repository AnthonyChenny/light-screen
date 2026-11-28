import AppKit
import Testing

@testable import LightScreen

private final class FakeWindowSystem: WindowAccess {
    var trusted = true
    var screens = [DisplayInfo]()
    var open = [LiveWindow]()
    var moves = [(id: UInt32, frame: CGRect)]()
    var raised = [UInt32]()
    var launched = [String]()
    var running = Set<String>()
    var refused = Set<UInt32>()
    var onEvent: ((SystemEvent) -> Void)?
    var prompts = 0

    func displays() -> [DisplayInfo] { screens }
    func windows() -> [LiveWindow] { open }
    func move(_ id: UInt32, to frame: CGRect) -> CGRect? {
        guard !refused.contains(id), setFrame(id, frame) else { return nil }
        moves.append((id, frame))
        return frame
    }
    @discardableResult
    func setFrame(_ id: UInt32, _ frame: CGRect) -> Bool {
        guard let index = open.firstIndex(where: { $0.id == id }) else { return false }
        let old = open[index]
        open[index] = LiveWindow(id: id, app: old.app, name: old.name, frame: frame)
        return true
    }
    func frame(_ id: UInt32) -> CGRect? { open.first(where: { $0.id == id })?.frame }
    func raise(_ id: UInt32) { raised.append(id) }
    func launch(_ bundleID: String) {
        launched.append(bundleID)
        running.insert(bundleID)
    }
    func isRunning(_ bundleID: String) -> Bool {
        running.contains(bundleID) || open.contains(where: { $0.app == bundleID })
    }
    func requestAccess() { prompts += 1 }
    func start(_ handler: @escaping (SystemEvent) -> Void) { onEvent = handler }
}

@MainActor
private final class TestDesk {
    let system = FakeWindowSystem()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store: StateStore
    let engine: DeskEngine
    let laptop: DisplayInfo
    let left: DisplayInfo
    let right: DisplayInfo

    init() {
        func screen(_ id: String, x: CGFloat, width: CGFloat) -> DisplayInfo {
            let visible = CGRect(x: x, y: 24, width: width, height: 800)
            return DisplayInfo(
                id: id, name: id == "internal" ? "内建屏" : "PHL 275E1",
                frame: CGRect(x: x, y: 0, width: width, height: 824),
                visible: visible, isBuiltin: id == "internal")
        }
        laptop = screen("internal", x: 0, width: 1000)
        left = screen("serial-A", x: -1200, width: 1200)
        right = screen("serial-B", x: 1000, width: 1200)
        store = StateStore(file: folder.appendingPathComponent("state.json"))
        engine = DeskEngine(system: system, store: store)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func live(_ id: UInt32, _ app: String, _ frame: CGRect) -> LiveWindow {
        LiveWindow(id: id, app: "sample." + app, name: app, frame: frame)
    }

    func start(_ screens: [DisplayInfo], windows: [LiveWindow]) {
        system.screens = screens
        system.open = windows
        engine.start()
    }

    func save(_ name: String) throws -> UUID {
        engine.save(name)
        return try #require(engine.workspaces.first { $0.name == name }?.id)
    }
}

@MainActor
struct EngineTests {
    @Test func savesUpdatesAndDeletesWorkspaceWithoutLosingOtherBindings() throws {
        let desk = TestDesk()
        let screen = desk.laptop
        let engine = desk.engine
        desk.start([screen], windows: [desk.live(1, "编辑器", screen.visible)])
        let original = try desk.save("开发")
        #expect(engine.defaultWorkspace(for: [screen.id]) == original)
        engine.save(" 开发 ")
        #expect(engine.workspaces.count == 1)
        let alternate = try desk.save("阅读")
        engine.bindDefault(alternate)
        engine.rename(original, to: "研发")
        engine.rename(original, to: "阅读")
        #expect(engine.workspaces.first { $0.id == original }?.name == "研发")
        let changed = CGRect(x: 151, y: 80, width: 440, height: 360)
        desk.system.setFrame(1, changed)
        engine.update(original)
        engine.restore(original)
        #expect(desk.system.frame(1) == changed)
        let reloaded = DeskEngine(system: desk.system, store: desk.store)
        #expect(reloaded.activeID == original)
        #expect(reloaded.defaultWorkspace(for: [screen.id]) == alternate)
        let saved = try #require(reloaded.workspaces.first { $0.id == original }?.slots.first)
        #expect(LayoutPlanner.resolve(saved.placement, on: [screen]) == changed)
        reloaded.delete(original)
        #expect(reloaded.activeID == nil)
        #expect(reloaded.defaultWorkspace(for: [screen.id]) == alternate)
        reloaded.delete(alternate)
        #expect(reloaded.defaultWorkspace(for: [screen.id]) == nil)
        #expect(try desk.store.load().workspaces.isEmpty)
    }

    @Test func persistenceFailureLeavesPublishedStateAndPreviousDiskDataIntact() throws {
        let desk = TestDesk()
        let engine = desk.engine
        desk.start([desk.laptop], windows: [desk.live(1, "编辑器", desk.laptop.visible)])
        let original = try desk.save("开发")
        let bytes = try Data(contentsOf: desk.store.file)
        let backup = desk.folder.appendingPathComponent("original")
        // A directory at the target deterministically makes an atomic write fail.
        try FileManager.default.moveItem(at: desk.store.file, to: backup)
        try FileManager.default.createDirectory(at: desk.store.file, withIntermediateDirectories: false)
        engine.rename(original, to: "不应生效")
        #expect(engine.workspaces.first?.name == "开发")
        #expect(engine.status.contains("失败"))
        #expect(try Data(contentsOf: backup) == bytes)
        let invalid = Data("{broken".utf8)
        try FileManager.default.removeItem(at: desk.store.file)
        try invalid.write(to: desk.store.file)
        let damaged = DeskEngine(system: desk.system, store: desk.store)
        damaged.save("不得覆盖无效文件")
        #expect(try Data(contentsOf: desk.store.file) == invalid)
        #expect(damaged.workspaces.isEmpty)
    }

    @Test func closingReflowsOnlyAffectedScreenAndReopeningRestoresOriginalRatio() throws {
        let desk = TestDesk()
        let engine = desk.engine
        let system = desk.system
        let sixty = CGRect(x: -1200, y: 24, width: 720, height: 800)
        let forty = CGRect(x: -480, y: 24, width: 480, height: 800)
        desk.start(
            [desk.laptop, desk.left],
            windows: [desk.live(1, "编辑器", sixty), desk.live(2, "浏览器", forty), desk.live(3, "笔记", desk.laptop.visible)])
        _ = try desk.save("双屏")
        engine.setAuto(true)
        system.moves.removeAll()
        system.open.removeAll { $0.id == 2 }
        engine.rescan()
        #expect(system.frame(1) == desk.left.visible)
        #expect(system.moves.map(\.id) == [1])
        #expect(engine.state.memories.isEmpty)
        let fresh = desk.live(20, "浏览器", desk.laptop.visible)
        system.open.append(fresh)
        engine.rescan()
        #expect(system.frame(1) == sixty)
        #expect(system.frame(20) == forty)
        #expect(!system.moves.contains { $0.id == 3 })
    }

    @Test func manualMemoryAndNamedSnapshotRemainIndependentAcrossRestarts() throws {
        let desk = TestDesk()
        let engine = desk.engine
        let system = desk.system
        let saved = CGRect(x: 0, y: 24, width: 600, height: 800)
        let manual = CGRect(x: 0, y: 24, width: 700, height: 800)
        desk.start([desk.laptop], windows: [desk.live(1, "编辑器", saved)])
        let workspace = try desk.save("开发")
        system.setFrame(1, manual)
        engine.receive(.geometry(1))
        engine.rescan()
        let memory = try #require(engine.state.memories[desk.laptop.id]?.first)
        #expect(LayoutPlanner.resolve(memory.placement, on: [desk.laptop]) == manual)
        engine.restore(workspace)
        #expect(system.frame(1) == saved)
        system.open.removeAll()
        engine.rescan()
        system.open.append(desk.live(100, "编辑器", desk.laptop.visible))
        engine.rescan()
        #expect(system.frame(100) == manual)
        engine.restore(workspace)
        #expect(system.frame(100) == saved)
        let persisted = try desk.store.load()
        #expect(persisted.memories[desk.laptop.id]?.first == memory)
        #expect(persisted.workspaces.first?.slots.first?.placement == LayoutPlanner.capture(saved, on: desk.laptop))
    }

    @Test func lateLaunchedWindowUsesWorkspaceTargetOnFirstArrival() throws {
        let desk = TestDesk()
        let engine = desk.engine
        let system = desk.system
        let saved = CGRect(x: 0, y: 24, width: 600, height: 800)
        let manual = CGRect(x: 0, y: 24, width: 700, height: 800)
        desk.start([desk.laptop], windows: [desk.live(1, "会议", saved)])
        let workspace = try desk.save("会议")
        engine.setLaunchApps(["sample.会议", "sample.无关应用"], for: workspace)
        #expect(engine.workspaces.first?.launchApps == ["sample.会议"])
        system.setFrame(1, manual)
        engine.receive(.geometry(1))
        engine.rescan()
        system.open.removeAll()
        engine.rescan()
        engine.restore(workspace)
        #expect(system.launched == ["sample.会议"])
        engine.restore(workspace)
        #expect(system.launched == ["sample.会议"])
        system.open = [desk.live(8, "会议", desk.laptop.visible)]
        engine.rescan()
        #expect(system.frame(8) == saved)
        system.open.removeAll()
        engine.rescan()
        system.open = [desk.live(9, "会议", desk.laptop.visible)]
        engine.rescan()
        #expect(system.frame(9) == manual)
    }

    @Test func ignoresExtraWindowsDuringRestoreAndReportsRefusedGeometry() throws {
        let desk = TestDesk()
        let engine = desk.engine
        let system = desk.system
        let target = CGRect(x: 0, y: 24, width: 600, height: 800)
        desk.start(
            [desk.laptop],
            windows: [desk.live(1, "编辑器", target), desk.live(2, "浏览器", CGRect(x: 600, y: 24, width: 400, height: 800))])
        let workspace = try desk.save("开发")
        engine.setAuto(true)
        system.open.append(desk.live(3, "文档", desk.laptop.visible))
        system.setFrame(1, desk.laptop.visible)
        system.refused.insert(1)
        engine.restore(workspace)
        #expect(system.frame(3) == desk.laptop.visible)
        #expect(!system.raised.contains(3))
        #expect(engine.status.contains("编辑器"))
        system.refused.remove(1)
        engine.restore(workspace)
        #expect(system.frame(1) == target)
        #expect(!system.moves.contains { $0.id == 3 })
        #expect(system.launched.isEmpty)
    }

    @Test func detectsDifferentDualScreenPairsAndKeepsManualSelectionOnActivation() throws {
        let desk = TestDesk()
        let system = desk.system
        let engine = desk.engine
        desk.start([desk.laptop], windows: [desk.live(1, "会议", desk.laptop.visible)])
        let single = try desk.save("会议")
        system.screens = [desk.laptop, desk.left]
        engine.handleTopology()
        let withLeft = try desk.save("双屏左")
        system.screens = [desk.laptop, desk.right]
        engine.handleTopology()
        let withRight = try desk.save("双屏右")
        engine.setFollow(true)
        #expect(engine.defaultWorkspace(for: [desk.left.id, desk.laptop.id]) == withLeft)
        #expect(engine.defaultWorkspace(for: [desk.right.id, desk.laptop.id]) == withRight)
        system.screens = [desk.left, desk.laptop]
        engine.handleTopology()
        #expect(engine.activeID == withLeft)
        engine.restore(single)
        engine.receive(.activation)
        engine.rescan()
        engine.handleTopology()
        #expect(engine.activeID == single)
        system.screens = [desk.right, desk.laptop]
        engine.handleTopology()
        #expect(engine.activeID == withRight)
    }

    @Test func coalescesDockDisconnectIntoSingleScreenThenReturnsToThree() async throws {
        let desk = TestDesk()
        let engine = desk.engine
        let system = desk.system
        let meeting = CGRect(x: 0, y: 24, width: 630, height: 800)
        let notes = CGRect(x: 630, y: 24, width: 370, height: 800)
        desk.start([desk.laptop], windows: [desk.live(1, "会议", meeting), desk.live(2, "笔记", notes)])
        let single = try desk.save("单屏会议")
        system.screens = [desk.laptop, desk.left]
        engine.handleTopology()
        _ = try desk.save("双屏")
        system.screens = [desk.laptop, desk.left, desk.right]
        engine.handleTopology()
        system.setFrame(1, desk.left.visible)
        system.setFrame(2, desk.right.visible)
        let triple = try desk.save("三屏")
        engine.setFollow(true)
        system.moves.removeAll()
        system.screens = [desk.laptop, desk.left]
        system.onEvent?(.topology)
        system.onEvent?(.geometry(1))
        system.onEvent?(.activation)
        system.screens = [desk.laptop]
        system.setFrame(1, desk.laptop.visible)
        system.setFrame(2, desk.laptop.visible)
        system.onEvent?(.topology)
        try await Task.sleep(nanoseconds: 950_000_000)
        #expect(engine.activeID == single)
        #expect(system.frame(1) == meeting)
        #expect(system.frame(2) == notes)
        #expect(system.moves.count == 2)
        #expect(engine.state.memories.isEmpty)
        system.screens = [desk.laptop, desk.left, desk.right]
        system.onEvent?(.topology)
        system.onEvent?(.windows)
        try await Task.sleep(nanoseconds: 950_000_000)
        #expect(engine.activeID == triple)
        #expect(system.frame(1) == desk.left.visible)
        #expect(system.frame(2) == desk.right.visible)
    }

    @Test func permissionRevocationStopsWritesAndExplicitRecoveryWorks() throws {
        let desk = TestDesk()
        let engine = desk.engine
        let system = desk.system
        desk.start([desk.laptop], windows: [desk.live(1, "会议", desk.laptop.visible)])
        let workspace = try desk.save("会议")
        system.trusted = false
        engine.handleTopology()
        system.setFrame(1, CGRect(x: 10, y: 40, width: 600, height: 500))
        engine.restore(workspace)
        engine.tileNow()
        engine.setAuto(true)
        #expect(!engine.trusted && !engine.autoTile)
        #expect(system.moves.isEmpty)
        engine.requestAccess()
        #expect(system.prompts == 1)
        system.trusted = true
        engine.handleTopology()
        engine.restore(workspace)
        #expect(system.frame(1) == desk.laptop.visible)
    }
}

extension EngineTests {
    @Test func delayedLaunchFromPreviousWorkspaceLeavesMeetingGeometryAlone() throws {
        let desk = TestDesk()
        let engine = desk.engine
        let system = desk.system
        let editor = desk.live(1, "编辑器", desk.laptop.visible)
        let chat = desk.live(2, "聊天", desk.laptop.visible)
        desk.start([desk.laptop], windows: [chat])
        let meeting = try desk.save("单屏会议")
        system.open = [editor]
        let work = try desk.save("编辑")
        engine.setLaunchApps([editor.app], for: work)
        system.open = [chat]
        engine.setAuto(true)
        engine.restore(work)
        engine.restore(meeting)
        system.moves.removeAll()
        system.open.append(desk.live(3, "编辑器", CGRect(x: 40, y: 70, width: 300, height: 300)))
        engine.rescan()
        #expect(engine.activeID == meeting)
        #expect(system.moves.isEmpty)
    }

    @Test func reopeningWithAutoPausedLeavesOtherWindowsWhereTheyAre() throws {
        let desk = TestDesk()
        let engine = desk.engine
        let system = desk.system
        let first = CGRect(x: 0, y: 24, width: 600, height: 800)
        let second = CGRect(x: 600, y: 24, width: 400, height: 800)
        desk.start([desk.laptop], windows: [desk.live(1, "编辑器", first), desk.live(2, "笔记", second)])
        _ = try desk.save("开发")
        system.open.removeAll { $0.id == 2 }
        engine.rescan()
        let untracked = CGRect(x: 75, y: 100, width: 480, height: 470)
        system.setFrame(1, untracked)
        system.open.append(desk.live(3, "笔记", desk.laptop.visible))
        engine.rescan()
        #expect(system.frame(1) == untracked)
        #expect(system.frame(3) == second)
    }

    @Test func wakingWithSameScreensRestoresSelectedWorkspaceWhenFollowing() async throws {
        let desk = TestDesk()
        let engine = desk.engine
        let system = desk.system
        let original = CGRect(x: 80, y: 60, width: 540, height: 440)
        desk.start([desk.laptop], windows: [desk.live(1, "编辑器", original)])
        _ = try desk.save("开发")
        engine.setFollow(true)
        system.setFrame(1, desk.laptop.visible)
        system.onEvent?(.wake)
        try await Task.sleep(nanoseconds: 850_000_000)
        #expect(system.frame(1) == original)
    }
}
