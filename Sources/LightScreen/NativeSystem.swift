import AppKit
import ApplicationServices

/// Geometry exposed by this adapter is in Quartz global *points*, with the primary display's top left at zero.
final class NativeSystem {
    private var elements: [CGWindowID: AXUIElement] = [:]
    private let notifications = NativeNotifications()
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    private let testProcess: pid_t?

    init(testProcess: pid_t? = nil) {
        self.testProcess = testProcess
        // Applied only to AX requests issued by this process. A stalled app must not block the menu indefinitely.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
    }

    var trusted: Bool { AXIsProcessTrusted() }

    func requestAccess() {
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        if !trusted { _ = AXIsProcessTrustedWithOptions(prompt as CFDictionary) }
        if let settings = URL(
            string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility")
        {
            NSWorkspace.shared.open(settings)
        }
    }

    func start(_ handler: @escaping (SystemEvent) -> Void) {
        startMouseMonitor(handler)
        notifications.start { [weak self] event, element in
            if case .geometry = event, let element {
                if let id = self?.elements.first(where: { CFEqual($0.value, element) })?.key {
                    handler(.geometry(id))
                } else {
                    handler(.windows)
                }
            } else {
                handler(event)
            }
        }
    }

    func displays() -> [DisplayInfo] {
        struct Screen {
            let id: CGDirectDisplayID
            let hardware: String
            let model: String
            let uuid: String?
            let name: String
            let frame: CGRect
            let visible: CGRect
            let builtin: Bool
        }
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        func quartz(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
        }
        let all: [Screen] = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let id = number.uint32Value
            guard CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay else { return nil }
            let builtin = CGDisplayIsBuiltin(id) != 0
            let serial = CGDisplaySerialNumber(id)
            let hasSerial = serial != 0 && serial != UInt32.max
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map {
                CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
            }
            let identity: String
            if builtin {
                identity = "builtin"
            } else if hasSerial {
                identity = "serial:\(CGDisplayVendorNumber(id)):\(CGDisplayModelNumber(id)):\(serial)"
            } else if let uuid {
                identity = "uuid:\(uuid)"
            } else {
                identity = "ambiguous:\(id)"
            }
            let model = "\(CGDisplayVendorNumber(id)):\(CGDisplayModelNumber(id))"
            return Screen(
                id: id, hardware: identity, model: model, uuid: uuid, name: screen.localizedName,
                frame: quartz(screen.frame), visible: quartz(screen.visibleFrame), builtin: builtin)
        }
        return all.map { screen in
            // Identical serials do exist. Never silently substitute a different owner's panel.
            let sameID = all.filter { $0.hardware == screen.hardware }
            let id = sameID.count == 1 ? screen.hardware : "ambiguous:\(screen.uuid ?? String(screen.id)):\(screen.id)"
            var name = screen.builtin ? "内建屏" : screen.name
            let twins = all.filter { !$0.builtin && $0.model == screen.model }
            if twins.count == 2, let other = twins.first(where: { $0.id != screen.id }) {
                let dx = screen.frame.midX - other.frame.midX
                let dy = screen.frame.midY - other.frame.midY
                let side = abs(dx) >= abs(dy) ? (dx < 0 ? "左" : "右") : (dy < 0 ? "上" : "下")
                name = "外接\(side)屏 · \(screen.name)"
            }
            return DisplayInfo(
                id: id, name: name, frame: screen.frame, visible: screen.visible, isBuiltin: screen.builtin)
        }
    }

    private struct Surface {
        let id: CGWindowID
        let pid: pid_t
        let frame: CGRect
    }

    private struct Candidate {
        let element: AXUIElement
        let frame: CGRect
        let eligible: Bool
        let resizable: Bool
    }

    private func onScreenSurfaces() -> [Surface] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let entries = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return entries.compactMap { entry in
            guard let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != ownPID,
                (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                ((entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 1, frame.height > 1
            else { return nil }
            return Surface(id: id, pid: pid, frame: frame)
        }
    }

    private var lastSurfaces: [CGWindowID: CGRect] = [:]

    func inventoryChanged() -> Bool {
        let snapshot = Dictionary(uniqueKeysWithValues: onScreenSurfaces().map { ($0.id, $0.frame) })
        return snapshot != lastSurfaces
    }

    func windows() -> [LiveWindow] {
        guard trusted else {
            elements.removeAll()
            notifications.clearAccessibility()
            return []
        }
        let surfaces = onScreenSurfaces()
        lastSurfaces = Dictionary(uniqueKeysWithValues: surfaces.map { ($0.id, $0.frame) })
        let groups = Dictionary(grouping: surfaces, by: \.pid)
        var live: [CGWindowID: LiveWindow] = [:]
        var next: [CGWindowID: AXUIElement] = [:]
        let apps = NSWorkspace.shared.runningApplications.filter { app in
            guard app.processIdentifier != ownPID, !app.isTerminated else { return false }
            // The smoke fixture is an accessory app so an already-running tiler never manages it.
            if let testProcess { return app.processIdentifier == testProcess }
            return app.activationPolicy == .regular
        }
        notifications.prune(keeping: Set(apps.map(\.processIdentifier)))
        for app in apps {
            let pid = app.processIdentifier
            let application = AXUIElementCreateApplication(pid)
            // Observe apps without windows too: the first new window of an already-running app matters.
            notifications.observe(app: application, pid: pid)
            guard !app.isHidden, let owned = groups[pid], let bundle = app.bundleIdentifier else { continue }
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &result) == .success,
                let windows = result as? [AXUIElement]
            else { continue }
            let candidates = windows.compactMap { Self.candidate($0) }
            let exact = candidates.compactMap { item -> (CGWindowID, Candidate)? in
                guard let windowID = Self.windowID, item.eligible else { return nil }
                var id: CGWindowID = 0
                guard windowID(item.element, &id) == .success, id != 0 else { return nil }
                return (id, item)
            }
            for surface in owned {
                let matches = candidates.filter { Self.aligned($0.frame, surface.frame) }
                let unique = matches.count == 1 && owned.filter({ Self.aligned($0.frame, matches[0].frame) }).count == 1
                let cached = matches.first { elements[surface.id] == $0.element }
                guard
                    let item = exact.first(where: { $0.0 == surface.id })?.1 ?? cached
                        ?? (unique ? matches.first : nil),
                    item.eligible, !next.values.contains(item.element)
                else { continue }
                next[surface.id] = item.element
                live[surface.id] = LiveWindow(
                    id: surface.id, app: bundle, name: app.localizedName ?? bundle, frame: item.frame)
            }
            // Keep registrations only for windows still reported by the app.
            notifications.observe(windows: windows, pid: pid)
        }
        elements = next
        // Core Graphics orders these front to back. Stable matching of same-app windows happens above this layer.
        return surfaces.compactMap { live[$0.id] }
    }

    private static func aligned(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= 1.5 && abs(lhs.minY - rhs.minY) <= 1.5 && abs(lhs.width - rhs.width) <= 1.5
            && abs(lhs.height - rhs.height) <= 1.5
    }

    private static func candidate(_ element: AXUIElement) -> Candidate? {
        let attrs = [
            kAXPositionAttribute, kAXSizeAttribute, kAXRoleAttribute, kAXSubroleAttribute,
            kAXMinimizedAttribute, "AXFullScreen", kAXModalAttribute,
        ]
        guard let values = attributes(element, attrs), let frame = rect(values) else { return nil }
        let ordinary = values[2] as? String == kAXWindowRole && values[3] as? String == kAXStandardWindowSubrole
        let excluded =
            (values[4] as? NSNumber)?.boolValue == true || (values[5] as? NSNumber)?.boolValue == true
            || (values[6] as? NSNumber)?.boolValue == true
        var canMove = DarwinBoolean(false)
        var canSize = DarwinBoolean(false)
        let resizable =
            AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &canSize) == .success
            && canSize.boolValue
        let eligible =
            ordinary && !excluded
            && AXUIElementIsAttributeSettable(element, kAXPositionAttribute as CFString, &canMove) == .success
            && canMove.boolValue
        return Candidate(element: element, frame: frame, eligible: eligible, resizable: resizable)
    }

    private static func attributes(_ element: AXUIElement, _ names: [String]) -> [AnyObject]? {
        var array: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &array) == .success,
            let values = array as? [AnyObject], values.count == names.count
        else { return nil }
        return values
    }

    private static func rect(_ values: [AnyObject]) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID(),
            AXValueGetValue(values[0] as! AXValue, .cgPoint, &point),
            AXValueGetValue(values[1] as! AXValue, .cgSize, &size),
            point.x.isFinite, point.y.isFinite, size.width.isFinite, size.height.isFinite,
            size.width > 0, size.height > 0
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        attributes(element, [kAXPositionAttribute, kAXSizeAttribute]).flatMap(rect)
    }

    // A screen/Space can disappear between scanning the desktop and applying a restore.
    // Check visibility again, by the exact Quartz ID, before touching the cached AX window.
    private func currentElement(_ id: CGWindowID) -> AXUIElement? {
        guard trusted, let element = elements[id],
            let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
            let surface = list.first,
            (surface[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true,
            let owner = (surface[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
        else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, owner == pid else { return nil }
        return element
    }

    func move(_ id: UInt32, to frame: CGRect) -> CGRect? {
        guard let element = currentElement(id), let candidate = Self.candidate(element), candidate.eligible,
            !frame.isInfinite, !frame.isNull, frame.origin.x.isFinite, frame.origin.y.isFinite,
            frame.width.isFinite, frame.height.isFinite, frame.width > 0, frame.height > 0
        else { return nil }
        let before = candidate.frame
        if Self.aligned(before, frame) { return before }
        var point = frame.origin
        var size = frame.size
        guard let origin = AXValueCreate(.cgPoint, &point), let dimensions = AXValueCreate(.cgSize, &size) else {
            return nil
        }
        // Resizing on the destination display avoids constraining a large external window to the laptop's size.
        // Reapply the origin after resizing because some apps keep their old edge pinned.
        if before.origin != point {
            _ = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, origin)
        }
        if candidate.resizable, before.size != size {
            _ = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dimensions)
        }
        if let actual = Self.frame(of: element) {
            if abs(actual.minX - frame.minX) <= 1.5 && abs(actual.minY - frame.minY) <= 1.5 { return actual }
            _ = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, origin)
        }
        return Self.frame(of: element)
    }

    // This optional AX bridge gives an exact Quartz identity even for two identical Safari frames.
    // When unavailable use the previous AX identity or the unambiguous public geometry match.
    private typealias WindowIDLookup = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let windowID: WindowIDLookup? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow"
    )
    .map { unsafeBitCast($0, to: WindowIDLookup.self) }

    func windowFrame(_ id: UInt32) -> CGRect? {
        guard let element = currentElement(id) else { return nil }
        return Self.frame(of: element)
    }

    func focus(_ id: UInt32) {
        guard let element = currentElement(id) else { return }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return }
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        _ = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    private var mouseToken: Any?
    private var hoverToken: Any?
    private var hoverTask: DispatchWorkItem?
    private var pointerHandler: ((SystemEvent) -> Void)?
    private var pointerCandidate = false
    private var lastDragTime = Date.distantPast

    private func windowAt(_ point: CGPoint) -> UInt32? {
        guard trusted else { return nil }
        var element: AXUIElement?
        guard
            AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element)
                == .success,
            let element
        else { return nil }
        var value: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &value)
        let window: AXUIElement
        if let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            window = (value as! AXUIElement)
        } else {
            window = element
        }
        return elements.first { CFEqual($0.value, window) }?.key
    }

    private func startMouseMonitor(_ handler: @escaping (SystemEvent) -> Void) {
        pointerHandler = handler
        guard mouseToken == nil else { return }
        mouseToken = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
            [weak self] e in
            guard let self else { return }
            let point = e.cgEvent?.location ?? .zero
            switch e.type {
            case .leftMouseDown:
                self.hoverTask?.cancel()
                self.pointerCandidate = false
                if let id = self.windowAt(point) {
                    self.pointerCandidate = true
                    handler(.pointerDown(id, point))
                }
            case .leftMouseDragged where self.pointerCandidate:
                if Date().timeIntervalSince(self.lastDragTime) > 0.055 {
                    self.lastDragTime = Date()
                    handler(.pointerDrag(point))
                }
            case .leftMouseUp where self.pointerCandidate:
                self.pointerCandidate = false
                handler(.pointerUp(point))
            default: break
            }
        }
    }

    func setHoverEnabled(_ value: Bool) {
        hoverTask?.cancel()
        if let hoverToken {
            NSEvent.removeMonitor(hoverToken)
            self.hoverToken = nil
        }
        guard value else { return }
        hoverToken = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            guard let self else { return }
            self.hoverTask?.cancel()
            guard !self.pointerCandidate, let point = event.cgEvent?.location else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self, NSEvent.pressedMouseButtons == 0,
                    let id = self.windowAt(point)
                else { return }
                self.pointerHandler?(.hover(id))
            }
            self.hoverTask = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
    }

    deinit {
        hoverTask?.cancel()
        if let mouseToken { NSEvent.removeMonitor(mouseToken) }
        if let hoverToken { NSEvent.removeMonitor(hoverToken) }
    }

    func raise(_ id: UInt32) {
        guard let element = currentElement(id) else { return }
        _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    func launch(_ bundleID: String) {
        guard !isRunning(bundleID), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
    }

    func isRunning(_ bundleID: String) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains { !$0.isTerminated }
    }
}
