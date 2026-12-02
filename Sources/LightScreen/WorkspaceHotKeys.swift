import AppKit
import Carbon
import SwiftUI

enum AppCommand: String, CaseIterable, Identifiable {
    case panel, arrange, cycle
    var id: UUID {
        let suffix: String
        switch self {
        case .panel: suffix = "01"
        case .arrange: suffix = "02"
        case .cycle: suffix = "03"
        }
        return UUID(uuidString: "0B918D5D-6B88-4328-A619-45036DC54B" + suffix)!
    }
    var suggested: Shortcut {
        let code: UInt32
        switch self {
        case .panel: code = 35
        case .arrange: code = 17
        case .cycle: code = 48
        }
        return Shortcut(keyCode: code, modifiers: UInt32(controlKey | optionKey))
    }
    var label: String {
        switch self {
        case .panel: return "打开轻屏"
        case .arrange: return "整理当前屏"
        case .cycle: return "切换堆叠窗口"
        }
    }
}

/// Carbon delivers the registered combinations without an input-monitoring permission.
final class WorkspaceHotKeys: ObservableObject {
    private struct Registration {
        let shortcut: Shortcut
        let eventID: UInt32
        let handle: EventHotKeyRef
    }

    private let signature: OSType = 0x4C53_484B  // LSHK
    private var handler: EventHandlerRef?
    private var nextID: UInt32 = 1
    private var registrations: [UUID: Registration] = [:]
    private var lastRequested: [UUID: Shortcut] = [:]
    @Published private(set) var failures: [UUID: String] = [:]
    var onTrigger: ((UUID) -> Void)?
    var recording = false

    init() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var identifier = EventHotKeyID()
                let result = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &identifier)
                let manager = Unmanaged<WorkspaceHotKeys>.fromOpaque(context).takeUnretainedValue()
                guard result == noErr, identifier.signature == manager.signature,
                    let id = manager.registrations.first(where: { $0.value.eventID == identifier.id })?.key
                else {
                    return OSStatus(eventNotHandledErr)
                }
                if !manager.recording { manager.onTrigger?(id) }
                return noErr
            }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    deinit {
        for entry in registrations.values { UnregisterEventHotKey(entry.handle) }
        if let handler { RemoveEventHandler(handler) }
    }

    /// Register the new chord before releasing the old one so a conflict cannot break a working shortcut.
    func assign(_ shortcut: Shortcut?, to id: UUID) -> String? {
        guard let shortcut else {
            remove(id)
            return nil
        }
        if registrations[id]?.shortcut == shortcut { return nil }
        guard handler != nil else { return "系统快捷键服务不可用，请重新打开「\(appDisplayName)」。" }
        if registrations.contains(where: { $0.key != id && $0.value.shortcut == shortcut }) {
            return "轻屏的其他操作已使用这组快捷键。"
        }
        var handle: EventHotKeyRef?
        let identifier = EventHotKeyID(signature: signature, id: nextID)
        let result = RegisterEventHotKey(
            shortcut.keyCode, shortcut.modifiers, identifier,
            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &handle)
        guard result == noErr, let handle else { return "这组快捷键无法注册，可能已被系统或其他应用占用。" }
        nextID &+= 1
        remove(id)
        registrations[id] = Registration(shortcut: shortcut, eventID: identifier.id, handle: handle)
        return nil
    }

    func sync(_ workspaces: [Workspace], commands: [String: Shortcut] = [:]) {
        var desired = Dictionary(
            uniqueKeysWithValues: workspaces.compactMap { item in
                item.shortcut.map { (item.id, $0) }
            })
        for command in AppCommand.allCases { desired[command.id] = commands[command.rawValue] }
        guard desired != lastRequested else { return }
        lastRequested = desired
        for id in Array(registrations.keys) where desired[id] != registrations[id]?.shortcut { remove(id) }
        var errors: [UUID: String] = [:]
        for (id, shortcut) in desired {
            if let issue = assign(shortcut, to: id) { errors[id] = issue }
        }
        if failures != errors { failures = errors }
    }

    private func remove(_ id: UUID) {
        if let old = registrations.removeValue(forKey: id) { UnregisterEventHotKey(old.handle) }
        if failures[id] != nil { failures.removeValue(forKey: id) }
    }

    static func text(_ shortcut: Shortcut) -> String {
        let modifiers = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        let symbols = modifiers.filter { shortcut.modifiers & UInt32($0.0) != 0 }.map(\.1).joined()
        let keyNames: [UInt32: String] = [
            36: "↩", 48: "⇥", 49: "空格", 51: "⌫", 53: "⎋",
            123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        if let key = keyNames[shortcut.keyCode] { return symbols + key }
        let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        if let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
            let data = unsafeBitCast(property, to: CFData.self)
            if let bytes = CFDataGetBytePtr(data) {
                let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
                var dead: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 8)
                let result = UCKeyTranslate(
                    layout, UInt16(shortcut.keyCode), UInt16(kUCKeyActionDisplay),
                    0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                    &dead, chars.count, &length, &chars)
                if result == noErr && length > 0 {
                    return symbols + String(utf16CodeUnits: chars, count: length).uppercased()
                }
            }
        }
        return symbols + "键 \(shortcut.keyCode)"
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let record: (Shortcut) -> Void
    let cancel: () -> Void
    let invalid: () -> Void

    func makeNSView(context: Context) -> Recorder {
        let view = Recorder()
        updateNSView(view, context: context)
        return view
    }
    func updateNSView(_ view: Recorder, context: Context) {
        view.record = record
        view.cancel = cancel
        view.invalid = invalid
    }

    final class Recorder: NSView {
        var record: ((Shortcut) -> Void)?
        var cancel: (() -> Void)?
        var invalid: (() -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { DispatchQueue.main.async { [weak self, weak window] in window?.makeFirstResponder(self) } }
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self, event.type == .keyDown else { return false }
            keyDown(with: event)
            return true
        }
        override func keyDown(with event: NSEvent) {
            guard !event.isARepeat else { return }
            if event.keyCode == 53 {
                cancel?()
                return
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard !flags.intersection([.command, .control, .option]).isEmpty else {
                invalid?()
                return
            }
            let mapping: [(NSEvent.ModifierFlags, Int)] = [
                (.command, cmdKey), (.control, controlKey),
                (.option, optionKey), (.shift, shiftKey),
            ]
            let modifiers = mapping.reduce(UInt32(0)) { $0 | (flags.contains($1.0) ? UInt32($1.1) : 0) }
            record?(Shortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers))
        }
    }
}
