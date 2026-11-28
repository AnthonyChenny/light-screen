import AppKit
import ApplicationServices

private let nativeAccessibilityCallback: AXObserverCallback = { _, element, notification, context in
    guard let context else { return }
    let receiver = Unmanaged<NativeNotifications>.fromOpaque(context).takeUnretainedValue()
    receiver.receive(element, notification as String)
}

/// Owns app- and window-level registrations as long as their process is alive.
final class NativeNotifications {
    private final class ProcessObservation {
        let observer: AXObserver
        var windows: Set<AXUIElement> = []
        var appRegistered = false
        var retryAfter = Date.distantPast

        init(_ observer: AXObserver) {
            self.observer = observer
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }

        deinit {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    private let appNotifications = [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ]
    private let windowNotifications = [
        kAXUIElementDestroyedNotification, kAXMovedNotification, kAXResizedNotification,
        kAXWindowMovedNotification, kAXWindowResizedNotification,
    ]
    private var observations: [pid_t: ProcessObservation] = [:]
    private var systemSubscriptions: [(NotificationCenter, NSObjectProtocol)] = []
    private var handler: ((SystemEvent, AXUIElement?) -> Void)?

    func start(_ handler: @escaping (SystemEvent, AXUIElement?) -> Void) {
        self.handler = handler
        guard systemSubscriptions.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        subscribe(.default, NSApplication.didChangeScreenParametersNotification, .topology)
        subscribe(workspace, NSWorkspace.didWakeNotification, .wake)
        subscribe(workspace, NSWorkspace.activeSpaceDidChangeNotification, .space)
        subscribe(workspace, NSWorkspace.didActivateApplicationNotification, .activation)
        for name in [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
        ] {
            subscribe(workspace, name, .windows)
        }
    }

    private func subscribe(_ center: NotificationCenter, _ name: Notification.Name, _ event: SystemEvent) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.handler?(event, nil)
        }
        systemSubscriptions.append((center, token))
    }

    deinit {
        for (center, token) in systemSubscriptions { center.removeObserver(token) }
        observations.removeAll()
    }

    func clearAccessibility() { observations.removeAll() }

    func prune(keeping pids: Set<pid_t>) {
        for pid in Array(observations.keys) where !pids.contains(pid) {
            observations.removeValue(forKey: pid)
        }
    }

    func observe(app: AXUIElement, pid: pid_t) {
        guard handler != nil else { return }
        let state: ProcessObservation
        if let existing = observations[pid] {
            state = existing
        } else {
            var value: AXObserver?
            guard AXObserverCreate(pid, nativeAccessibilityCallback, &value) == .success, let value else { return }
            state = ProcessObservation(value)
            observations[pid] = state
        }
        guard !state.appRegistered, Date() >= state.retryAfter else { return }
        state.appRegistered = register(appNotifications, on: app, state: state)
    }

    func observe(windows: [AXUIElement], pid: pid_t) {
        guard let state = observations[pid], Date() >= state.retryAfter else { return }
        let current = Set(windows)
        for gone in state.windows.subtracting(current) {
            // A destroyed AX object no longer accepts removal. Dropping its registration is harmless.
            for name in windowNotifications { _ = AXObserverRemoveNotification(state.observer, gone, name as CFString) }
            state.windows.remove(gone)
        }
        for window in current.subtracting(state.windows) {
            guard register(windowNotifications, on: window, state: state) else { break }
            state.windows.insert(window)
        }
    }

    private func register(_ names: [String], on element: AXUIElement, state: ProcessObservation) -> Bool {
        for name in names {
            let response = AXObserverAddNotification(
                state.observer, element, name as CFString,
                Unmanaged.passUnretained(self).toOpaque())
            // Some providers only publish a subset. Retry transient failures without busy-looping.
            if response == .cannotComplete {
                state.retryAfter = Date().addingTimeInterval(5)
                return false
            }
        }
        return true
    }

    fileprivate func receive(_ element: AXUIElement, _ notification: String) {
        switch notification {
        case kAXMovedNotification, kAXResizedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification:
            handler?(.geometry(nil), element)
        case kAXFocusedWindowChangedNotification:
            handler?(.activation, nil)
        default:
            handler?(.windows, nil)
        }
    }
}
