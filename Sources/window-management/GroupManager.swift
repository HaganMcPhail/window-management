import AppKit
import ApplicationServices
import WindowManagementCore

/// Keeps tab groups' real windows stacked in one frame under a tab bar.
@MainActor
final class GroupManager {
    let model = TabGroups(barHeight: 28)
    private var windows: [CGWindowID: AXWindow] = [:]
    private var bars: [Int: (panel: OverlayPanel, view: TabBarView)] = [:]
    private var observers: [pid_t: AXObserver] = [:]
    private var ignoreChangesUntil = Date.distantPast
    private var pendingSync: [CGWindowID: DispatchWorkItem] = [:]
    private let dropHighlight = Highlight()
    private var lastBarDragMove: TimeInterval = 0

    /// Set by the drag watcher while the user drags a window by its title bar.
    var draggingWindow: CGWindowID?

    init() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.focusChanged() }
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.appQuit(app.processIdentifier) }
        }
    }

    func isGrouped(_ id: CGWindowID) -> Bool {
        model.group(containing: id) != nil
    }

    /// Bars of groups other than `excluding`, for drop targeting.
    func barFrames(excluding groupID: Int?) -> [(groupID: Int, frame: CGRect)] {
        model.groups.filter { $0.id != groupID }.map { ($0.id, $0.barRect(height: model.barHeight)) }
    }

    // MARK: Changing groups

    func join(_ window: AXWindow, with target: AXWindow) {
        let targetFrame = model.group(containing: target.id)?.frame ?? target.frame
        guard let targetFrame, let result = model.join(window.id, with: target.id, targetFrame: targetFrame) else {
            NSSound.beep()
            return
        }
        track(window)
        track(target)
        handle(result.removal)
        apply(result.group, focusActive: true)
    }

    /// Joins every window of `groupID` with `target`.
    func merge(_ groupID: Int, with target: AXWindow) {
        let targetFrame = model.group(containing: target.id)?.frame ?? target.frame
        guard let targetFrame, let group = model.merge(groupID, with: target.id, targetFrame: targetFrame) else {
            NSSound.beep()
            return
        }
        track(target)
        removeBar(groupID)
        apply(group, focusActive: true)
    }

    /// Takes a window out of its group. `nudge` offsets it so it doesn't
    /// stay hidden behind the group (not needed after a drag-out).
    func pullOut(_ id: CGWindowID, nudge: Bool) {
        let removal = model.remove(id)
        guard removal != .notGrouped else { return }
        if nudge, let window = windows[id], let frame = window.frame {
            ignoreChanges()
            window.setFrame(frame.offsetBy(dx: 40, dy: 40))
            window.focus()
        }
        untrack(id)
        handle(removal)
    }

    func setFrame(_ frame: CGRect, ofGroupContaining id: CGWindowID) {
        guard let group = model.group(containing: id) else { return }
        model.setFrame(frame.integral, of: group.id)
        if let updated = model.group(id: group.id) { apply(updated, focusActive: false) }
    }

    /// After the user resized a grouped window by its edges.
    func adoptResize(of id: CGWindowID) {
        guard let window = windows[id], let frame = window.frame else { return }
        setFrame(model.outerFrame(forWindowFrame: frame), ofGroupContaining: id)
    }

    /// Puts a group back in place, e.g. after a title-bar drag that went nowhere.
    func restore(groupContaining id: CGWindowID) {
        if let group = model.group(containing: id) { apply(group, focusActive: false) }
    }

    func select(_ id: CGWindowID) {
        model.activate(id)
        guard let group = model.group(containing: id) else { return }
        windows[id]?.focus()
        updateBar(group)
        bars[group.id]?.panel.orderFrontRegardless()
    }

    func cycleFocusedGroup(by offset: Int) {
        guard let focused = AXWindow.focused(), let next = model.cycle(groupOf: focused.id, by: offset) else {
            NSSound.beep()
            return
        }
        select(next)
    }

    // MARK: Applying to real windows

    private func apply(_ group: TabGroup, focusActive: Bool) {
        ignoreChanges()
        let rect = group.windowRect(barHeight: model.barHeight)
        for id in group.windows where id != group.active {
            windows[id]?.setFrame(rect)
        }
        if let active = windows[group.active] {
            active.setFrame(rect)
            if focusActive { active.focus() } else { active.raise() }
        }
        updateBar(group)
        bars[group.id]?.panel.orderFrontRegardless()
    }

    private func handle(_ removal: GroupRemoval) {
        switch removal {
        case .notGrouped:
            break
        case .removed(let groupID):
            if let group = model.group(id: groupID) {
                windows[group.active]?.raise()
                updateBar(group)
            }
        case .dissolved(let remaining, let frame):
            ignoreChanges()
            windows[remaining]?.setFrame(frame)
            untrack(remaining)
            removeStaleBars()
        }
    }

    private func updateBar(_ group: TabGroup) {
        let entry = bars[group.id] ?? makeBar(group.id)
        entry.view.tabs = group.windows.map { id in
            let window = windows[id]
            return TabModel(window: id, title: window?.title ?? "Window", icon: window?.app?.icon, isActive: id == group.active)
        }
        entry.panel.move(to: group.barRect(height: model.barHeight))
        if !entry.panel.isVisible { entry.panel.orderFrontRegardless() }
        removeStaleBars()
    }

    private func makeBar(_ groupID: Int) -> (panel: OverlayPanel, view: TabBarView) {
        let view = TabBarView()
        view.onSelect = { [weak self] in self?.select($0) }
        view.onPullOut = { [weak self] in self?.pullOut($0, nudge: true) }
        view.onDragMoved = { [weak self] in self?.barDragMoved(groupID, cursor: $0) }
        view.onDragEnded = { [weak self] in self?.barDragEnded(groupID, cursor: $0) }
        let entry = (panel: OverlayPanel(content: view, level: .normal, clickThrough: false), view: view)
        bars[groupID] = entry
        return entry
    }

    private func removeBar(_ groupID: Int) {
        bars.removeValue(forKey: groupID)?.panel.orderOut(nil)
    }

    private func removeStaleBars() {
        let live = Set(model.groups.map(\.id))
        for id in bars.keys where !live.contains(id) {
            removeBar(id)
        }
    }

    private func ignoreChanges() {
        ignoreChangesUntil = Date().addingTimeInterval(0.5)
    }

    // MARK: Dragging a whole group by its tab bar

    private func barDragMoved(_ groupID: Int, cursor: CGPoint) {
        guard let group = model.group(id: groupID), let panel = bars[groupID]?.panel else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastBarDragMove > 0.03 {
            lastBarDragMove = now
            ignoreChanges()
            let origin = panel.axFrame.origin
            for id in group.windows {
                windows[id]?.setPosition(CGPoint(x: origin.x, y: origin.y + model.barHeight))
            }
        }
        if let target = dropTarget(at: cursor, excludingGroup: groupID) {
            dropHighlight.show(target.frame, style: .target, label: "Tab into \(target.window.appName)")
        } else {
            dropHighlight.hide()
        }
    }

    private func barDragEnded(_ groupID: Int, cursor: CGPoint) {
        dropHighlight.hide()
        guard let group = model.group(id: groupID), let panel = bars[groupID]?.panel else { return }
        if let target = dropTarget(at: cursor, excludingGroup: groupID) {
            merge(groupID, with: target.window)
            return
        }
        let origin = panel.axFrame.origin
        model.setFrame(CGRect(origin: origin, size: group.frame.size), of: groupID)
        if let updated = model.group(id: groupID) { apply(updated, focusActive: true) }
    }

    /// A window (or another group's tab bar) whose title strip is under the cursor.
    func dropTarget(at point: CGPoint, excludingGroup groupID: Int?, excludingWindow excluded: CGWindowID? = nil) -> (window: AXWindow, frame: CGRect)? {
        for bar in barFrames(excluding: groupID) where bar.frame.contains(point) {
            if let group = model.group(id: bar.groupID), let window = windows[group.active] {
                return (window, group.frame)
            }
        }
        let skip = Set(model.group(id: groupID ?? -1)?.windows ?? []).union(excluded.map { [$0] } ?? [])
        for candidate in WindowServer.visibleWindows() where !skip.contains(candidate.id) {
            guard candidate.frame.contains(point) else { continue }
            let titleStrip = CGRect(x: candidate.frame.minX, y: candidate.frame.minY, width: candidate.frame.width, height: 36)
            guard titleStrip.contains(point), let window = AXWindow.find(candidate.id, pid: candidate.pid) else { return nil }
            if let group = model.group(containing: candidate.id) { return (window, group.frame) }
            return (window, candidate.frame)
        }
        return nil
    }

    // MARK: Following the real windows

    private func track(_ window: AXWindow) {
        windows[window.id] = window
        guard let observer = observer(for: window.pid) else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXResizedNotification, kAXMovedNotification] {
            AXObserverAddNotification(observer, window.element, name as CFString, refcon)
        }
    }

    private func untrack(_ id: CGWindowID) {
        guard let window = windows.removeValue(forKey: id), let observer = observers[window.pid] else { return }
        for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXResizedNotification, kAXMovedNotification] {
            AXObserverRemoveNotification(observer, window.element, name as CFString)
        }
    }

    private func observer(for pid: pid_t) -> AXObserver? {
        if let existing = observers[pid] { return existing }
        var observer: AXObserver?
        guard AXObserverCreate(pid, groupObserverCallback, &observer) == .success, let observer else { return nil }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(observer, AXUIElementCreateApplication(pid), kAXFocusedWindowChangedNotification as CFString, refcon)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
        return observer
    }

    fileprivate func handle(_ notification: String, element: AXUIElement) {
        switch notification {
        case kAXFocusedWindowChangedNotification:
            focusChanged()
        case kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification:
            guard let id = windows.first(where: { CFEqual($0.value.element, element) })?.key else { return }
            let removal = model.remove(id)
            untrack(id)
            handle(removal)
        case kAXMovedNotification, kAXResizedNotification:
            guard Date() > ignoreChangesUntil,
                  let id = windows.first(where: { CFEqual($0.value.element, element) })?.key,
                  id != draggingWindow,
                  model.group(containing: id)?.active == id else { return }
            // Something other than a mouse drag moved the front tab (an app,
            // another tool): bring the rest of the group along once it settles.
            pendingSync[id]?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.adoptResize(of: id) }
            pendingSync[id] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        default:
            break
        }
    }

    private func focusChanged() {
        guard let focused = AXWindow.focused(), let group = model.group(containing: focused.id) else { return }
        if group.active != focused.id {
            model.activate(focused.id)
        }
        if let updated = model.group(id: group.id) {
            updateBar(updated)
        }
        bars[group.id]?.panel.orderFrontRegardless()
    }

    private func appQuit(_ pid: pid_t) {
        for (id, window) in windows where window.pid == pid {
            let removal = model.remove(id)
            windows[id] = nil
            handle(removal)
        }
        if let observer = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
    }
}

private func groupObserverCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let manager = Unmanaged<GroupManager>.fromOpaque(refcon).takeUnretainedValue()
    let name = notification as String
    MainActor.assumeIsolated { manager.handle(name, element: element) }
}
