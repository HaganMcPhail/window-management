import AppKit
import ApplicationServices

@MainActor
protocol WindowTrackerDelegate: AnyObject {
    func trackerDidAdd(_ window: AXWindow)
    func trackerDidRemove(_ id: CGWindowID)
    func trackerFocusChanged()
}

/// Discovers manageable windows across running apps and reports changes.
@MainActor
final class WindowTracker {
    weak var delegate: WindowTrackerDelegate?
    private(set) var windows: [CGWindowID: AXWindow] = [:]
    private var observers: [pid_t: AXObserver] = [:]
    private var rescanTimer: Timer?

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                self?.watch(app)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.scan(pid: app.processIdentifier) }
            }
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.forget(pid: app.processIdentifier) }
        }
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.delegate?.trackerFocusChanged() }
        }
        for app in NSWorkspace.shared.runningApplications {
            watch(app)
        }
        rescanAll()
        rescanTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.rescanAll() }
        }
    }

    func rescanAll() {
        let pids = Set(observers.keys)
        for pid in pids {
            scan(pid: pid)
        }
        for (id, window) in windows where !pids.contains(window.pid) {
            remove(id)
        }
    }

    func focusedWindowID() -> CGWindowID? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        let focused: AXUIElement? = element.value(kAXFocusedWindowAttribute)
        return focused?.windowID
    }

    private func watch(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != ProcessInfo.processInfo.processIdentifier, observers[pid] == nil else {
            return
        }
        var observer: AXObserver?
        guard AXObserverCreate(pid, axCallback, &observer) == .success, let observer else { return }
        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXUIElementDestroyedNotification] {
            AXObserverAddNotification(observer, appElement, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    private func forget(pid: pid_t) {
        if let observer = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        for (id, window) in windows where window.pid == pid {
            remove(id)
        }
    }

    func scan(pid: pid_t) {
        let appElement = AXUIElementCreateApplication(pid)
        let elements: [AXUIElement] = appElement.value(kAXWindowsAttribute) ?? []
        var seen = Set<CGWindowID>()
        for element in elements {
            guard let window = AXWindow(element: element, pid: pid) else { continue }
            if let existing = windows[window.id] {
                if existing.isMinimized || existing.isFullscreen {
                    continue
                }
                seen.insert(window.id)
                continue
            }
            guard window.isManageable else { continue }
            seen.insert(window.id)
            windows[window.id] = window
            if let observer = observers[pid] {
                let refcon = Unmanaged.passUnretained(self).toOpaque()
                AXObserverAddNotification(observer, element, kAXUIElementDestroyedNotification as CFString, refcon)
                AXObserverAddNotification(observer, element, kAXWindowMiniaturizedNotification as CFString, refcon)
            }
            delegate?.trackerDidAdd(window)
        }
        for (id, window) in windows where window.pid == pid && !seen.contains(id) {
            remove(id)
        }
    }

    private func remove(_ id: CGWindowID) {
        guard windows.removeValue(forKey: id) != nil else { return }
        delegate?.trackerDidRemove(id)
    }

    fileprivate func handle(_ notification: String, element: AXUIElement) {
        guard let pid = element.pid else { return }
        switch notification {
        case kAXWindowCreatedNotification:
            // Many apps finish configuring a window just after announcing it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.scan(pid: pid) }
        case kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification:
            if let match = windows.first(where: { CFEqual($0.value.element, element) }) {
                remove(match.key)
            } else {
                scan(pid: pid)
            }
        case kAXFocusedWindowChangedNotification:
            delegate?.trackerFocusChanged()
        default:
            break
        }
    }
}

private func axCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
    let name = notification as String
    MainActor.assumeIsolated {
        tracker.handle(name, element: element)
    }
}
