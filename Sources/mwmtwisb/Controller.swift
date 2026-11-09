import AppKit
import Carbon.HIToolbox
import MWMCore

@MainActor
final class Controller: WindowTrackerDelegate {
    let workspace = Workspace()
    let tracker = WindowTracker()
    private let tap = EventTap()
    private let hotKeys = HotKeys()
    private let overlays = OverlayManager()
    private var options = LayoutOptions()

    private(set) var layout: LayoutResult
    private(set) var isRunning = false
    private(set) var tapActive = false
    /// Windows actually on screen after the last layout.
    private var visibleWindows: Set<CGWindowID> = []
    /// Frame we last asked each window to take, and what it really took.
    private var applied: [CGWindowID: CGRect] = [:]
    private var actual: [CGWindowID: CGRect] = [:]
    private var parked: Set<CGWindowID> = []
    /// Tiles whose window refused to shrink to fit; shown as icons instead.
    private var refusedTiles: Set<Int> = []
    private var suppressFocusUntil = Date.distantPast
    private var layoutScheduled = false

    private struct Drag {
        let window: CGWindowID
        let startFrame: CGRect
        var moving = false
    }
    private var drag: Drag?
    private var swallowNextMouseUp = false
    private var lastDragUpdate: TimeInterval = 0

    private struct Pinch {
        let captured: Bool
        var total: CGFloat = 0
        var fired = false
    }
    private var pinch: Pinch?

    var pinchAnywhere = UserDefaults.standard.bool(forKey: "pinchAnywhere") {
        didSet { UserDefaults.standard.set(pinchAnywhere, forKey: "pinchAnywhere") }
    }
    var onChange: (() -> Void)?

    init() {
        layout = workspace.layout(screen: ScreenGeometry.workArea)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        overlays.onSelectTab = { [weak self] in self?.selectTab($0) }
        overlays.onPullOut = { [weak self] in self?.pullOut($0) }
        overlays.onDoubleClickTabs = { [weak self] nodeID in
            guard let self, let node = self.workspace.node(id: nodeID) else { return }
            self.workspace.toggleFocus(node)
            self.relayout()
        }
        overlays.onClickIcon = { [weak self] in self?.zoomToReadable($0) }

        tap.handler = { [unowned self] type, event in self.handle(type, event) }
        tapActive = tap.start()
        registerHotKeys()
        tracker.delegate = self
        tracker.start()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
        relayout()
    }

    // MARK: Layout

    func setNeedsLayout() {
        guard !layoutScheduled else { return }
        layoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.layoutScheduled = false
            self?.relayout()
        }
    }

    func relayout() {
        guard isRunning else { return }
        syncFloatingFrames()
        let next = workspace.layout(screen: ScreenGeometry.workArea, options: options)
        suppressFocusUntil = Date().addingTimeInterval(0.6)

        var visible = Set<CGWindowID>()
        var refused = Set<Int>()
        for tile in next.tiles where !tile.isDesktop && !tile.isIcon {
            guard let id = tile.activeWindow, let window = tracker.windows[id] else { continue }
            let result = place(window, in: tile.windowRect)
            if result.width <= tile.windowRect.width + 40, result.height <= tile.windowRect.height + 40 {
                visible.insert(id)
            } else {
                refused.insert(tile.nodeID)
            }
        }
        for (id, frame) in next.floatingFrames {
            guard let window = tracker.windows[id] else { continue }
            place(window, in: frame)
            visible.insert(id)
        }
        for id in workspace.managedWindows where !visible.contains(id) {
            if let window = tracker.windows[id] { park(window) }
        }

        layout = next
        visibleWindows = visible
        refusedTiles = refused
        updateOverlays()
        onChange?()
    }

    @discardableResult
    private func place(_ window: AXWindow, in rect: CGRect) -> CGRect {
        let rect = rect.integral
        if applied[window.id] == rect, !parked.contains(window.id), let known = actual[window.id] {
            return known
        }
        window.setFrame(rect)
        parked.remove(window.id)
        applied[window.id] = rect
        let result = window.frame ?? rect
        actual[window.id] = result
        return result
    }

    private func park(_ window: AXWindow) {
        guard !parked.contains(window.id) else { return }
        window.setPosition(ScreenGeometry.parkingSpot)
        parked.insert(window.id)
        applied[window.id] = nil
        actual[window.id] = nil
    }

    /// Picks up moves/resizes the user made to floating windows since the last layout.
    private func syncFloatingFrames() {
        for (id, _) in workspace.floating where !parked.contains(id) {
            guard let last = applied[id], let window = tracker.windows[id], let frame = window.frame else { continue }
            if abs(frame.minX - last.minX) > 2 || abs(frame.minY - last.minY) > 2
                || abs(frame.width - last.width) > 2 || abs(frame.height - last.height) > 2 {
                workspace.setFloatingFrame(id, frame: layout.desktopSpace(frame) ?? frame)
                applied[id] = nil
            }
        }
    }

    private func updateOverlays() {
        var bars: [Int: (rect: CGRect, tabs: [TabModel])] = [:]
        var icons: [IconModel] = []
        for tile in layout.tiles {
            if tile.isIcon || refusedTiles.contains(tile.nodeID) {
                icons.append(iconModel(for: tile))
            } else if let bar = tile.tabBarRect {
                bars[tile.nodeID] = (bar, tile.windows.map { id in
                    let window = tracker.windows[id]
                    return TabModel(
                        window: id,
                        title: window?.displayTitle ?? "Window",
                        icon: window?.app?.icon,
                        isActive: id == tile.activeWindow
                    )
                })
            }
        }
        overlays.update(tabBars: bars, icons: icons)
    }

    private func iconModel(for tile: Tile) -> IconModel {
        if tile.isDesktop {
            return IconModel(
                nodeID: tile.nodeID,
                rect: tile.rect,
                icon: NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app"),
                label: "Desktop",
                count: workspace.floating.count
            )
        }
        let app = tile.activeWindow.flatMap { tracker.windows[$0] }
        return IconModel(
            nodeID: tile.nodeID,
            rect: tile.rect,
            icon: app?.app?.icon,
            label: app?.appName ?? "Window",
            count: tile.windows.count
        )
    }

    // MARK: Tracker

    func trackerDidAdd(_ window: AXWindow) {
        guard !workspace.contains(window.id), var frame = window.frame else { return }
        let area = ScreenGeometry.workArea
        if ScreenGeometry.isMostlyOffscreen(frame) {
            let size = CGSize(width: min(frame.width, area.width * 0.7), height: min(frame.height, area.height * 0.7))
            frame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        }
        if layout.desktopRect != nil || !isRunning {
            workspace.addFloating(window.id, frame: frame)
        } else {
            let tiles = layout.tiles.filter { !$0.isDesktop && !$0.isIcon }
            if let largest = tiles.max(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }) {
                let edge: Edge = largest.rect.width >= largest.rect.height ? .right : .bottom
                workspace.dock(window.id, beside: largest.nodeID, edge: edge)
            } else {
                workspace.dockWrappingCamera(window.id, edge: .right, fraction: 0.5)
            }
        }
        setNeedsLayout()
    }

    func trackerDidRemove(_ id: CGWindowID) {
        workspace.remove(id)
        applied[id] = nil
        actual[id] = nil
        parked.remove(id)
        setNeedsLayout()
    }

    func trackerFocusChanged() {
        guard isRunning, Date() > suppressFocusUntil, drag == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let id = self.tracker.focusedWindowID(), self.workspace.contains(id),
                  !self.visibleWindows.contains(id) else { return }
            self.reveal(id)
        }
    }

    /// Brings a window that is parked (other view, background tab, or icon) into view.
    private func reveal(_ id: CGWindowID) {
        let screen = ScreenGeometry.workArea
        if let leaf = workspace.leaf(for: id) {
            workspace.activate(id)
            if !workspace.layout(screen: screen, options: options).visibleWindows.contains(id) {
                workspace.navigate(to: workspace.readableView(for: leaf.id, screen: screen, options: options) ?? leaf)
            }
        } else {
            let desktop = workspace.desktop
            workspace.navigate(to: workspace.readableView(for: desktop.id, screen: screen, options: options) ?? desktop)
        }
        relayout()
    }

    // MARK: Mouse and trackpad

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let point = event.location
        switch type {
        case .leftMouseDown:
            let clicks = event.getIntegerValueField(.mouseEventClickState)
            if clicks == 2 {
                if let id = dockedTitleBarHit(point) {
                    swallowNextMouseUp = true
                    DispatchQueue.main.async { [weak self] in self?.toggleFocus(window: id) }
                    return false
                }
                DispatchQueue.main.async { [weak self] in self?.desktopDoubleClick(at: point) }
            } else if clicks == 1 {
                DispatchQueue.main.async { [weak self] in self?.beginDrag(at: point) }
            }
            return true
        case .leftMouseDragged:
            let now = ProcessInfo.processInfo.systemUptime
            if drag != nil, now - lastDragUpdate > 0.03 {
                lastDragUpdate = now
                DispatchQueue.main.async { [weak self] in self?.updateDrag(at: point) }
            }
            return true
        case .leftMouseUp:
            if swallowNextMouseUp {
                swallowNextMouseUp = false
                return false
            }
            DispatchQueue.main.async { [weak self] in self?.endDrag(at: point) }
            return true
        default:
            if type.rawValue == EventTap.magnifyType {
                return handleMagnify(event, at: point)
            }
            return true
        }
    }

    private func dockedTitleBarHit(_ point: CGPoint) -> CGWindowID? {
        for tile in layout.tiles where !tile.isDesktop && !tile.isIcon {
            guard let id = tile.activeWindow, visibleWindows.contains(id) else { continue }
            let frame = actual[id] ?? tile.windowRect
            let titleBar = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 30)
            if titleBar.contains(point), WindowServer.topWindow(at: point) == id {
                return id
            }
        }
        return nil
    }

    private func desktopDoubleClick(at point: CGPoint) {
        guard let tile = layout.tiles.first(where: { $0.isDesktop && !$0.isIcon }), tile.rect.contains(point),
              WindowServer.topWindow(at: point) == nil, !WindowServer.isOverDesktopIcon(point) else { return }
        workspace.toggleFocus(workspace.desktop)
        relayout()
    }

    private func beginDrag(at point: CGPoint) {
        drag = nil
        guard let id = WindowServer.topWindow(at: point), workspace.contains(id),
              let window = tracker.windows[id], let frame = window.frame else { return }
        drag = Drag(window: id, startFrame: frame)
    }

    private func updateDrag(at point: CGPoint) {
        guard var current = drag, let frame = tracker.windows[current.window]?.frame else { return }
        if !current.moving, sameSize(frame, current.startFrame), distance(frame.origin, current.startFrame.origin) > 3 {
            current.moving = true
        }
        drag = current
        guard current.moving else { return }
        let target = workspace.dropTarget(for: current.window, at: point, layout: layout)
        overlays.showPreview(target?.preview)
    }

    private func endDrag(at point: CGPoint) {
        guard let finished = drag else { return }
        drag = nil
        overlays.showPreview(nil)
        guard let frame = tracker.windows[finished.window]?.frame else { return }
        let id = finished.window
        let moved = distance(frame.origin, finished.startFrame.origin) > 3
        if sameSize(frame, finished.startFrame) && (finished.moving || moved) {
            if let target = workspace.dropTarget(for: id, at: point, layout: layout) {
                workspace.applyDrop(target.action, window: id, frame: frame, layout: layout)
            }
            applied[id] = nil
            relayout()
        } else if !sameSize(frame, finished.startFrame) {
            if !workspace.isFloating(id) {
                workspace.applyResize(of: id, to: frame, layout: layout)
                applied.removeAll()
            }
            relayout()
        }
    }

    private func handleMagnify(_ event: CGEvent, at point: CGPoint) -> Bool {
        guard let nsEvent = NSEvent(cgEvent: event), nsEvent.type == .magnify else { return true }
        if nsEvent.phase.contains(.began) {
            pinch = Pinch(captured: pinchAnywhere || WindowServer.topWindow(at: point) == nil)
        }
        guard var gesture = pinch else { return true }
        if nsEvent.phase.contains(.ended) || nsEvent.phase.contains(.cancelled) {
            pinch = nil
            return !gesture.captured
        }
        guard gesture.captured else { return true }
        gesture.total += nsEvent.magnification
        if !gesture.fired, abs(gesture.total) > 0.3 {
            gesture.fired = true
            let zoomingIn = gesture.total > 0
            DispatchQueue.main.async { [weak self] in
                if zoomingIn { self?.zoomIn(at: point) } else { self?.zoomOut() }
            }
        }
        pinch = gesture
        return false
    }

    private func sameSize(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    // MARK: Commands

    func back() { if workspace.back() { relayout() } }
    func forward() { if workspace.forward() { relayout() } }
    func zoomOut() { if workspace.zoomOut() { relayout() } }

    func zoomIn() {
        let anchor = tracker.focusedWindowID().flatMap { workspace.leaf(for: $0) }
        if workspace.zoomIn(toward: anchor) { relayout() }
    }

    func zoomIn(at point: CGPoint) {
        if workspace.zoomIn(at: point, layout: layout) { relayout() }
    }

    func overview() {
        workspace.overview()
        relayout()
    }

    func toggleDesktop() {
        workspace.toggleFocus(workspace.desktop)
        relayout()
    }

    func toggleFocusOfFocusedWindow() {
        guard let id = tracker.focusedWindowID() else { return }
        toggleFocus(window: id)
    }

    func toggleFocus(window id: CGWindowID) {
        guard let leaf = workspace.leaf(for: id) else { return }
        workspace.toggleFocus(leaf)
        relayout()
    }

    func rotateFocusedSplit() {
        guard let id = tracker.focusedWindowID(), let leaf = workspace.leaf(for: id) else { return }
        if workspace.rotateSplit(containing: leaf.id) { relayout() }
    }

    func pullOutFocusedWindow() {
        guard let id = tracker.focusedWindowID() else { return }
        pullOut(id)
    }

    func pullOut(_ id: CGWindowID) {
        guard workspace.leaf(for: id) != nil else { return }
        let area = ScreenGeometry.workArea
        let size = CGSize(width: area.width * 0.55, height: area.height * 0.65)
        let frame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        workspace.undock(id, frame: frame)
        if layout.desktopRect == nil {
            let desktop = workspace.desktop
            workspace.navigate(to: workspace.readableView(for: desktop.id, screen: area, options: options) ?? desktop)
        }
        relayout()
        tracker.windows[id]?.focus()
    }

    func selectTab(_ id: CGWindowID) {
        workspace.activate(id)
        relayout()
        tracker.windows[id]?.focus()
    }

    func zoomToReadable(_ nodeID: Int) {
        let screen = ScreenGeometry.workArea
        guard let view = workspace.readableView(for: nodeID, screen: screen, options: options) else { return }
        workspace.navigate(to: view)
        relayout()
    }

    func saveFrame() {
        workspace.saveFrame(name: describe(workspace.camera))
        onChange?()
    }

    func goToFrame(at index: Int) {
        let frames = workspace.savedFrames
        guard frames.indices.contains(index) else { return }
        if workspace.goToFrame(id: frames[index].id) { relayout() }
    }

    func goToFrame(id: Int) {
        if workspace.goToFrame(id: id) { relayout() }
    }

    func removeFrame(id: Int) {
        workspace.removeFrame(id: id)
        onChange?()
    }

    func rescan() {
        tracker.rescanAll()
        applied.removeAll()
        relayout()
    }

    /// Puts every window somewhere visible so quitting never strands one off-screen.
    func restoreAll() {
        guard isRunning else { return }
        var offset: CGFloat = 0
        let area = ScreenGeometry.workArea
        for id in workspace.managedWindows {
            guard let window = tracker.windows[id] else { continue }
            if let frame = workspace.floating[id] {
                window.setFrame(frame)
            } else if parked.contains(id) {
                let size = actual[id]?.size ?? CGSize(width: area.width * 0.5, height: area.height * 0.6)
                window.setFrame(CGRect(x: area.minX + 60 + offset, y: area.minY + 40 + offset, width: size.width, height: size.height))
                offset += 28
            }
        }
        overlays.hideAll()
        isRunning = false
    }

    func describe(_ node: Node) -> String {
        if node.isDesktop { return "Desktop" }
        var names: [String] = []
        for leaf in node.leaves {
            let name = leaf.isDesktop ? "Desktop" : (leaf.activeWindow.flatMap { tracker.windows[$0]?.appName } ?? "Window")
            if !names.contains(name) { names.append(name) }
        }
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? "\(shown) +\(names.count - 3)" : shown
    }

    // MARK: Hot keys

    private func registerHotKeys() {
        hotKeys.register(kVK_LeftArrow) { [weak self] in self?.back() }
        hotKeys.register(kVK_RightArrow) { [weak self] in self?.forward() }
        hotKeys.register(kVK_UpArrow) { [weak self] in self?.zoomOut() }
        hotKeys.register(kVK_DownArrow) { [weak self] in self?.zoomIn() }
        hotKeys.register(kVK_ANSI_O) { [weak self] in self?.overview() }
        hotKeys.register(kVK_ANSI_D) { [weak self] in self?.toggleDesktop() }
        hotKeys.register(kVK_ANSI_F) { [weak self] in self?.toggleFocusOfFocusedWindow() }
        hotKeys.register(kVK_ANSI_R) { [weak self] in self?.rotateFocusedSplit() }
        hotKeys.register(kVK_ANSI_U) { [weak self] in self?.pullOutFocusedWindow() }
        hotKeys.register(kVK_ANSI_S) { [weak self] in self?.saveFrame() }
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for (index, key) in digits.enumerated() {
            hotKeys.register(key) { [weak self] in self?.goToFrame(at: index) }
        }
    }
}
