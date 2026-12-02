import Foundation

let appDisplayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "轻屏"

struct DisplayInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let frame: CGRect
    let visible: CGRect
    let isBuiltin: Bool
}

struct LiveWindow: Identifiable, Equatable {
    let id: UInt32
    let app: String
    let name: String
    let frame: CGRect
}

struct Placement: Codable, Equatable {
    var displayID: String
    var unit: CGRect
}

struct Slot: Codable, Equatable {
    var app: String
    var name: String
    var placement: Placement
}

enum LayoutKind: String, Codable, CaseIterable {
    case grid, columns, rows, side
}

struct TileRule: Codable, Equatable {
    var kind: LayoutKind = .grid
    var limit: Int = 4
}

struct Shortcut: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32
}

struct Workspace: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var displayIDs: [String]
    var slots: [Slot]
    var rules: [String: TileRule] = [:]
    var launchApps: Set<String> = []
    var shortcut: Shortcut?
}

struct DeskState: Codable, Equatable {
    var version = 1
    var autoTile = false
    var followDisplays = false
    var remember = true
    var activeID: UUID?
    var workspaces: [Workspace] = []
    var bindings: [String: UUID] = [:]
    var rules: [String: TileRule] = [:]
    var displayRoles: [String: String] = [:]
    var memories: [String: [Slot]] = [:]
    var excluded: Set<String> = []
    var hoverFocus: Bool?
    var mutedSizeAlerts: Set<String>?
    var commandKeys: [String: Shortcut]?
}

enum SystemEvent {
    case topology, wake, space, windows, activation
    case geometry(UInt32?)
    case pointerDown(UInt32, CGPoint), pointerDrag(CGPoint), pointerUp(CGPoint), hover(UInt32)
}

protocol WindowAccess: AnyObject {
    var trusted: Bool { get }
    func displays() -> [DisplayInfo]
    func windows() -> [LiveWindow]
    func inventoryChanged() -> Bool
    func move(_ id: UInt32, to frame: CGRect) -> CGRect?
    func focus(_ id: UInt32)
    func setHoverEnabled(_ value: Bool)
    func windowFrame(_ id: UInt32) -> CGRect?
    func raise(_ id: UInt32)
    func requestAccess()
    func start(_ handler: @escaping (SystemEvent) -> Void)
    func launch(_ bundleID: String)
    func isRunning(_ bundleID: String) -> Bool
}

extension WindowAccess {
    func inventoryChanged() -> Bool { true }
    func focus(_ id: UInt32) { raise(id) }
    func setHoverEnabled(_ value: Bool) {}
    func windowFrame(_ id: UInt32) -> CGRect? { windows().first { $0.id == id }?.frame }
}

extension NativeSystem: WindowAccess {}

struct StateStore {
    let file: URL

    init(file: URL? = nil) {
        self.file =
            file
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LightScreen/state.json")
    }

    func load() throws -> DeskState {
        guard FileManager.default.fileExists(atPath: file.path) else { return DeskState() }
        let state = try JSONDecoder().decode(DeskState.self, from: Data(contentsOf: file))
        guard state.version == 1 else { throw CocoaError(.fileReadUnknown) }
        return state
    }

    func save(_ state: DeskState) throws {
        let data = try JSONEncoder().encode(state)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }
}
