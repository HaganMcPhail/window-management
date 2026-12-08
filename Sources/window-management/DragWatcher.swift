import AppKit
import WindowManagementCore

/// Watches title-bar drags: dropping a window on another window's title bar
/// (or a tab bar) tabs them; dragging a tab's window away pulls it out.
/// Mouse events are only observed, never blocked.
@MainActor
final class DragWatcher {
    private let groups: GroupManager
    private let highlight = Highlight()
    private var port: CFMachPort?

    private struct Drag {
        let window: AXWindow
        let startFrame: CGRect
        var moving = false
    }
    private var drag: Drag?
    private var lastUpdate: TimeInterval = 0

    /// Drags shorter than this snap a grouped window back into its group.
    private let pullOutDistance: CGFloat = 40

    init(groups: GroupManager) {
        self.groups = groups
    }

    @discardableResult
    func start() -> Bool {
        guard port == nil else { return true }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: dragTapCallback,
            userInfo: refcon
        ) else { return false }
        self.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    fileprivate func reenable() {
        if let port { CGEvent.tapEnable(tap: port, enable: true) }
    }

    fileprivate func handle(_ type: CGEventType, at point: CGPoint) {
        switch type {
        case .leftMouseDown:
            DispatchQueue.main.async { [weak self] in self?.begin(at: point) }
        case .leftMouseDragged:
            let now = ProcessInfo.processInfo.systemUptime
            guard drag != nil, now - lastUpdate > 0.04 else { return }
            lastUpdate = now
            DispatchQueue.main.async { [weak self] in self?.update(at: point) }
        case .leftMouseUp:
            DispatchQueue.main.async { [weak self] in self?.end(at: point) }
        default:
            break
        }
    }

    private func begin(at point: CGPoint) {
        drag = nil
        guard let hit = WindowServer.topWindow(at: point) else { return }
        // Only title-bar presses can start a move; edge presses are resizes.
        let titleStrip = CGRect(x: hit.frame.minX, y: hit.frame.minY, width: hit.frame.width, height: 36)
        let grouped = groups.isGrouped(hit.id)
        guard titleStrip.contains(point) || grouped,
              let window = AXWindow.find(hit.id, pid: hit.pid), let frame = window.frame else { return }
        drag = Drag(window: window, startFrame: frame)
        if grouped { groups.draggingWindow = hit.id }
    }

    private func update(at point: CGPoint) {
        guard var current = drag, let frame = current.window.frame else { return }
        if !current.moving, sameSize(frame, current.startFrame), distance(frame.origin, current.startFrame.origin) > 3 {
            current.moving = true
        }
        drag = current
        guard current.moving else { return }
        if let target = target(for: current.window, at: point) {
            highlight.show(target.frame, style: .target, label: "Tab with \(target.window.appName)")
        } else {
            highlight.hide()
        }
    }

    private func end(at point: CGPoint) {
        highlight.hide()
        groups.draggingWindow = nil
        guard let finished = drag else { return }
        drag = nil
        guard let frame = finished.window.frame else { return }
        let id = finished.window.id
        let moved = distance(frame.origin, finished.startFrame.origin)

        if !sameSize(frame, finished.startFrame) {
            if groups.isGrouped(id) { groups.adoptResize(of: id) }
            return
        }
        guard finished.moving || moved > 3 else { return }
        if let target = target(for: finished.window, at: point) {
            groups.join(finished.window, with: target.window)
        } else if groups.isGrouped(id) {
            if moved >= pullOutDistance {
                groups.pullOut(id, nudge: false)
            } else {
                groups.restore(groupContaining: id)
            }
        }
    }

    private func target(for window: AXWindow, at point: CGPoint) -> (window: AXWindow, frame: CGRect)? {
        let ownGroup = groups.model.group(containing: window.id)?.id
        return groups.dropTarget(at: point, excludingGroup: ownGroup, excludingWindow: window.id)
    }

    private func sameSize(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}

private func dragTapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let watcher = Unmanaged<DragWatcher>.fromOpaque(refcon).takeUnretainedValue()
    let point = event.location
    MainActor.assumeIsolated {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            watcher.reenable()
        } else {
            watcher.handle(type, at: point)
        }
    }
    return Unmanaged.passUnretained(event)
}
