import AppKit
import Carbon.HIToolbox
import MWMCore

/// Owns one independent workspace per display and keeps real windows in
/// sync with them.
@MainActor
final class Controller: WindowTrackerDelegate {
    let tracker = WindowTracker()
    private let tap = EventTap()
    private let hotKeys = HotKeys()
    private let overlays = OverlayManager()
    private var options = LayoutOptions()

    private(set) var displays: [Display] = []
    private var spaces: [CGDirectDisplayID: Workspace] = [:]
    private var layouts: [CGDirectDisplayID: LayoutResult] = [:]
    private(set) var isRunning = false
    private(set) var tapActive = false
    /// Windows actually on screen after the last layout.
    private var visibleWindows: Set<CGWindowID> = []
    /// Frame we last asked each window to take, and what it really took.
    private var applied: [CGWindowID: CGRect] = [:]
    private var actual: [CGWindowID: CGRect] = [:]
    private var parked: Set<CGWindowID> = []
    /// Tiles whose window refused to shrink to fit; shown as icons instead.
    private var refusedTiles: Set<TileKey> = []
    private var suppressFocusUntil = Date.distantPast
    private var layoutScheduled = false

    private struct Drag {
        let window: CGWindowID
        let startFrame: CGRect
        let source: CGDirectDisplayID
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
        refreshDisplays()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        overlays.onSelectTab = { [weak self] in self?.selectTab($0) }
        overlays.onPullOut = { [weak self] in self?.pullOut($0) }
        overlays.onDoubleClickTabs = { [weak self] key in
            guard let self, let space = self.spaces[key.display], let node = space.node(id: key.node) else { return }
            space.toggleFocus(node)
            self.relayout()
        }
        overlays.onClickIcon = { [weak self] in self?.zoomToReadable($0) }
        overlays.onDragTabsMoved = { [weak self] key, point in
            guard let self else { return }
            self.overlays.showPreview(self.groupDropTarget(for: key, at: point)?.target.preview)
        }
        overlays.onDragTabsEnded = { [weak self] in self?.endGroupDrag($0, at: $1) }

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

    // MARK: Displays

    private func refreshDisplays() {
        let current = ScreenGeometry.currentDisplays()
        guard !current.isEmpty, current != displays else { return }
        let previous = displays
        displays = current
        for display in current where spaces[display.id] == nil {
            spaces[display.id] = Workspace()
        }
        let currentIDs = Set(current.map(\.id))
        let fallback = current[0]
        for gone in previous where !currentIDs.contains(gone.id) {
            guard let space = spaces.removeValue(forKey: gone.id) else { continue }
            layouts[gone.id] = nil
            for id in space.managedWindows {
                let frame = space.floating[id].map { Geometry.map($0, from: gone.workArea, to: fallback.workArea) }
                    ?? centered(size: actual[id]?.size, in: fallback.workArea)
                adopt(id, frame: frame, into: fallback, frameIsOnScreen: false)
            }
        }
    }

    private func display(id: CGDirectDisplayID) -> Display? {
        displays.first { $0.id == id }
    }

    private func display(at point: CGPoint) -> Display? {
        Geometry.screen(containing: point, among: displays.map(\.frame)).map { displays[$0] }
    }

    private func display(for rect: CGRect) -> Display? {
        Geometry.bestScreen(for: rect, among: displays.map(\.frame)).map { displays[$0] }
    }

    private func home(of window: CGWindowID) -> (display: Display, space: Workspace)? {
        for display in displays {
            if let space = spaces[display.id], space.contains(window) { return (display, space) }
        }
        return nil
    }

    private func isManaged(_ window: CGWindowID) -> Bool {
        home(of: window) != nil
    }

    /// The display keyboard commands act on: the focused window's, else the cursor's.
    private func activeDisplay() -> Display? {
        if let id = tracker.focusedWindowID(), let home = home(of: id) { return home.display }
        return display(at: ScreenGeometry.mouseLocation) ?? displays.first
    }

    private func resolve(_ displayID: CGDirectDisplayID?) -> (display: Display, space: Workspace)? {
        guard let display = displayID.flatMap({ display(id: $0) }) ?? activeDisplay(),
              let space = spaces[display.id] else { return nil }
        return (display, space)
    }

    /// The display under the cursor, which is where the menu bar was clicked.
    func menuContext() -> (display: Display, space: Workspace)? {
        guard let display = display(at: ScreenGeometry.mouseLocation) ?? displays.first,
              let space = spaces[display.id] else { return nil }
        return (display, space)
    }

    func statusContext() -> (display: Display, space: Workspace)? {
        resolve(nil)
    }

    private func centered(size: CGSize?, in area: CGRect) -> CGRect {
        let size = CGSize(
            width: min(size?.width ?? area.width * 0.55, area.width * 0.8),
            height: min(size?.height ?? area.height * 0.65, area.height * 0.8)
        )
        return CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// Hands a window to `display`: floating when its desktop is showing,
    /// otherwise docked beside the largest visible tile so it stays in view.
    /// `frameIsOnScreen` means the frame is where the window sits right now,
    /// possibly inside a scaled-down desktop tile.
    private func adopt(_ id: CGWindowID, frame: CGRect, into display: Display, frameIsOnScreen: Bool) {
        guard let space = spaces[display.id] else { return }
        guard let layout = layouts[display.id], layout.desktopRect == nil else {
            let desktopFrame = frameIsOnScreen ? (layouts[display.id]?.desktopSpace(frame) ?? frame) : frame
            space.addFloating(id, frame: desktopFrame)
            return
        }
        let tiles = layout.tiles.filter { !$0.isDesktop && !$0.isIcon }
        if let largest = tiles.max(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }) {
            let edge: Edge = largest.rect.width >= largest.rect.height ? .right : .bottom
            space.dock(id, beside: largest.nodeID, edge: edge)
        } else {
            space.dockWrappingCamera(id, edge: .right, fraction: 0.5)
        }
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
        refreshDisplays()
        syncFloatingFrames()
        suppressFocusUntil = Date().addingTimeInterval(0.6)

        var visible = Set<CGWindowID>()
        var refused = Set<TileKey>()
        var next: [CGDirectDisplayID: LayoutResult] = [:]
        for display in displays {
            guard let space = spaces[display.id] else { continue }
            let layout = space.layout(screen: display.workArea, options: options)
            next[display.id] = layout
            for tile in layout.tiles where !tile.isDesktop && !tile.isIcon {
                guard let id = tile.activeWindow, let window = tracker.windows[id] else { continue }
                let result = place(window, in: tile.windowRect)
                if result.width <= tile.windowRect.width + 40, result.height <= tile.windowRect.height + 40 {
                    visible.insert(id)
                } else {
                    refused.insert(TileKey(display: display.id, node: tile.nodeID))
                }
            }
            for (id, frame) in layout.floatingFrames {
                guard let window = tracker.windows[id] else { continue }
                place(window, in: frame)
                visible.insert(id)
            }
        }
        for display in displays {
            guard let space = spaces[display.id] else { continue }
            for id in space.managedWindows where !visible.contains(id) {
                if let window = tracker.windows[id] { park(window, near: display) }
            }
        }

        layouts = next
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

    private func park(_ window: AXWindow, near display: Display) {
        guard !parked.contains(window.id) else { return }
        let size = actual[window.id]?.size ?? window.frame?.size ?? CGSize(width: 800, height: 600)
        window.setPosition(Geometry.parkingOrigin(for: size, preferring: display.frame, screens: displays.map(\.frame)))
        parked.insert(window.id)
        applied[window.id] = nil
        actual[window.id] = nil
    }

    /// Picks up moves/resizes the user made to floating windows since the
    /// last layout, including moving one onto another display.
    private func syncFloatingFrames() {
        for display in displays {
            guard let space = spaces[display.id] else { continue }
            let layout = layouts[display.id]
            for id in Array(space.floating.keys) where !parked.contains(id) {
                guard let last = applied[id], let window = tracker.windows[id], let frame = window.frame else { continue }
                let changed = abs(frame.minX - last.minX) > 2 || abs(frame.minY - last.minY) > 2
                    || abs(frame.width - last.width) > 2 || abs(frame.height - last.height) > 2
                guard changed else { continue }
                applied[id] = nil
                if let destination = self.display(for: frame), destination.id != display.id {
                    space.remove(id)
                    adopt(id, frame: frame, into: destination, frameIsOnScreen: true)
                } else {
                    space.setFloatingFrame(id, frame: layout?.desktopSpace(frame) ?? frame)
                }
            }
        }
    }

    private func updateOverlays() {
        var bars: [TileKey: (rect: CGRect, tabs: [TabModel])] = [:]
        var icons: [IconModel] = []
        for (displayID, layout) in layouts {
            let space = spaces[displayID]
            for tile in layout.tiles {
                let key = TileKey(display: displayID, node: tile.nodeID)
                if tile.isIcon || refusedTiles.contains(key) {
                    icons.append(iconModel(for: tile, key: key, floatingCount: space?.floating.count ?? 0))
                } else if let bar = tile.tabBarRect {
                    bars[key] = (bar, tile.windows.map { id in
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
        }
        overlays.update(tabBars: bars, icons: icons)
    }

    private func iconModel(for tile: Tile, key: TileKey, floatingCount: Int) -> IconModel {
        if tile.isDesktop {
            return IconModel(
                key: key,
                rect: tile.rect,
                icon: NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app"),
                label: "Desktop",
                count: floatingCount
            )
        }
        let app = tile.activeWindow.flatMap { tracker.windows[$0] }
        return IconModel(key: key, rect: tile.rect, icon: app?.app?.icon, label: app?.appName ?? "Window", count: tile.windows.count)
    }

    // MARK: Tracker

    func trackerDidAdd(_ window: AXWindow) {
        guard !isManaged(window.id), var frame = window.frame else { return }
        if ScreenGeometry.isMostlyOffscreen(frame, displays: displays) {
            let target = display(at: ScreenGeometry.mouseLocation) ?? displays.first
            frame = centered(size: frame.size, in: target?.workArea ?? frame)
        }
        guard let destination = display(for: frame) else { return }
        adopt(window.id, frame: frame, into: destination, frameIsOnScreen: false)
        setNeedsLayout()
    }

    func trackerDidRemove(_ id: CGWindowID) {
        for space in spaces.values {
            space.remove(id)
        }
        applied[id] = nil
        actual[id] = nil
        parked.remove(id)
        setNeedsLayout()
    }

    func trackerFocusChanged() {
        guard isRunning, Date() > suppressFocusUntil, drag == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let id = self.tracker.focusedWindowID(), self.isManaged(id),
                  !self.visibleWindows.contains(id) else { return }
            self.reveal(id)
        }
    }

    /// Brings a window that is parked (other view, background tab, or icon) into view.
    private func reveal(_ id: CGWindowID) {
        guard let (display, space) = home(of: id) else { return }
        let screen = display.workArea
        if let leaf = space.leaf(for: id) {
            space.activate(id)
            if !space.layout(screen: screen, options: options).visibleWindows.contains(id) {
                space.navigate(to: space.readableView(for: leaf.id, screen: screen, options: options) ?? leaf)
            }
        } else {
            let desktop = space.desktop
            space.navigate(to: space.readableView(for: desktop.id, screen: screen, options: options) ?? desktop)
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
        for layout in layouts.values {
            for tile in layout.tiles where !tile.isDesktop && !tile.isIcon {
                guard let id = tile.activeWindow, visibleWindows.contains(id) else { continue }
                let frame = actual[id] ?? tile.windowRect
                let titleBar = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 30)
                if titleBar.contains(point), WindowServer.topWindow(at: point) == id {
                    return id
                }
            }
        }
        return nil
    }

    private func desktopDoubleClick(at point: CGPoint) {
        guard let display = display(at: point), let space = spaces[display.id], let layout = layouts[display.id],
              let tile = layout.tiles.first(where: { $0.isDesktop && !$0.isIcon }), tile.rect.contains(point),
              WindowServer.topWindow(at: point) == nil, !WindowServer.isOverDesktopIcon(point) else { return }
        space.toggleFocus(space.desktop)
        relayout()
    }

    private func beginDrag(at point: CGPoint) {
        drag = nil
        guard let id = WindowServer.topWindow(at: point), let home = home(of: id),
              let window = tracker.windows[id], let frame = window.frame else { return }
        drag = Drag(window: id, startFrame: frame, source: home.display.id)
    }

    private func dropTarget(for id: CGWindowID, at point: CGPoint) -> (display: Display, space: Workspace, target: DropTarget)? {
        guard let display = display(at: point), let space = spaces[display.id], let layout = layouts[display.id],
              let target = space.dropTarget(for: id, at: point, layout: layout) else { return nil }
        return (display, space, target)
    }

    private func updateDrag(at point: CGPoint) {
        guard var current = drag, let frame = tracker.windows[current.window]?.frame else { return }
        if !current.moving, sameSize(frame, current.startFrame), distance(frame.origin, current.startFrame.origin) > 3 {
            current.moving = true
        }
        drag = current
        guard current.moving else { return }
        overlays.showPreview(dropTarget(for: current.window, at: point)?.target.preview)
    }

    private func endDrag(at point: CGPoint) {
        guard let finished = drag else { return }
        drag = nil
        overlays.showPreview(nil)
        guard let frame = tracker.windows[finished.window]?.frame else { return }
        let id = finished.window
        let moved = distance(frame.origin, finished.startFrame.origin) > 3
        if sameSize(frame, finished.startFrame) && (finished.moving || moved) {
            if let drop = dropTarget(for: id, at: point), let layout = layouts[drop.display.id] {
                if drop.display.id != finished.source {
                    spaces[finished.source]?.remove(id)
                }
                let landed = drop.space.applyDrop(drop.target.action, window: id, frame: frame, layout: layout)
                if !landed, !isManaged(id) {
                    adopt(id, frame: frame, into: drop.display, frameIsOnScreen: true)
                }
            }
            applied[id] = nil
            relayout()
        } else if !sameSize(frame, finished.startFrame) {
            if let home = home(of: id), !home.space.isFloating(id), let layout = layouts[home.display.id] {
                home.space.applyResize(of: id, to: frame, layout: layout)
                applied.removeAll()
            }
            relayout()
        }
    }

    private func groupDropTarget(for key: TileKey, at point: CGPoint) -> (display: Display, space: Workspace, target: DropTarget)? {
        guard let display = display(at: point), let space = spaces[display.id], let layout = layouts[display.id] else {
            return nil
        }
        let ownLeaf = display.id == key.display ? key.node : nil
        guard let target = space.dropTarget(forGroup: ownLeaf, at: point, layout: layout) else { return nil }
        return (display, space, target)
    }

    /// Moves a whole tab group after its tab bar is dragged and released.
    private func endGroupDrag(_ key: TileKey, at point: CGPoint) {
        overlays.showPreview(nil)
        guard let source = spaces[key.display], let group = source.node(id: key.node), group.kind == .tabs,
              let drop = groupDropTarget(for: key, at: point), let layout = layouts[drop.display.id] else {
            relayout()
            return
        }
        let windows = group.windows
        let active = group.activeWindow

        var frames: [CGRect] = []
        if let desktop = layout.desktopRect {
            let tileSize = layouts[key.display]?.tile(nodeID: key.node)?.windowRect.size ?? desktop.size
            let size = CGSize(width: min(tileSize.width, desktop.width * 0.7), height: min(tileSize.height, desktop.height * 0.7))
            for index in windows.indices {
                let step = CGFloat(index) * 30
                let x = min(max(point.x - size.width / 2 + step, desktop.minX), desktop.maxX - size.width)
                let y = min(max(point.y - 12 + step, desktop.minY), desktop.maxY - size.height)
                frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            }
        }

        if drop.display.id != key.display {
            windows.forEach(source.remove)
        }
        let landed = drop.space.applyGroupDrop(
            drop.target.action, windows: windows, active: active, floatingFrames: frames, layout: layout
        )
        if !landed {
            for id in windows where !isManaged(id) {
                adopt(id, frame: tracker.windows[id]?.frame ?? drop.display.workArea, into: drop.display, frameIsOnScreen: true)
            }
        }
        windows.forEach { applied[$0] = nil }
        relayout()
        if let active { tracker.windows[active]?.focus() }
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
            let displayID = display(at: point)?.id
            DispatchQueue.main.async { [weak self] in
                if zoomingIn { self?.zoomIn(at: point) } else { self?.zoomOut(displayID) }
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

    // MARK: Commands (nil display = the focused window's display)

    func back(_ displayID: CGDirectDisplayID? = nil) {
        if resolve(displayID)?.space.back() == true { relayout() }
    }

    func forward(_ displayID: CGDirectDisplayID? = nil) {
        if resolve(displayID)?.space.forward() == true { relayout() }
    }

    func zoomOut(_ displayID: CGDirectDisplayID? = nil) {
        if resolve(displayID)?.space.zoomOut() == true { relayout() }
    }

    func zoomIn(_ displayID: CGDirectDisplayID? = nil) {
        guard let (_, space) = resolve(displayID) else { return }
        let anchor = tracker.focusedWindowID().flatMap { space.leaf(for: $0) }
        if space.zoomIn(toward: anchor) { relayout() }
    }

    func zoomIn(at point: CGPoint) {
        guard let display = display(at: point), let space = spaces[display.id], let layout = layouts[display.id] else { return }
        if space.zoomIn(at: point, layout: layout) { relayout() }
    }

    func overview(_ displayID: CGDirectDisplayID? = nil) {
        guard let (_, space) = resolve(displayID) else { return }
        space.overview()
        relayout()
    }

    func toggleDesktop(_ displayID: CGDirectDisplayID? = nil) {
        guard let (_, space) = resolve(displayID) else { return }
        space.toggleFocus(space.desktop)
        relayout()
    }

    func toggleFocusOfFocusedWindow() {
        guard let id = tracker.focusedWindowID() else { return }
        toggleFocus(window: id)
    }

    func toggleFocus(window id: CGWindowID) {
        guard let (_, space) = home(of: id), let leaf = space.leaf(for: id) else { return }
        space.toggleFocus(leaf)
        relayout()
    }

    func rotateFocusedSplit() {
        guard let id = tracker.focusedWindowID(), let (_, space) = home(of: id), let leaf = space.leaf(for: id) else { return }
        if space.rotateSplit(containing: leaf.id) { relayout() }
    }

    func pullOutFocusedWindow() {
        guard let id = tracker.focusedWindowID() else { return }
        pullOut(id)
    }

    func pullOut(_ id: CGWindowID) {
        guard let (display, space) = home(of: id), space.leaf(for: id) != nil else { return }
        let area = display.workArea
        space.undock(id, frame: centered(size: nil, in: area))
        if layouts[display.id]?.desktopRect == nil {
            let desktop = space.desktop
            space.navigate(to: space.readableView(for: desktop.id, screen: area, options: options) ?? desktop)
        }
        relayout()
        tracker.windows[id]?.focus()
    }

    func selectTab(_ id: CGWindowID) {
        home(of: id)?.space.activate(id)
        relayout()
        tracker.windows[id]?.focus()
    }

    func zoomToReadable(_ key: TileKey) {
        guard let display = display(id: key.display), let space = spaces[key.display],
              let view = space.readableView(for: key.node, screen: display.workArea, options: options) else { return }
        space.navigate(to: view)
        relayout()
    }

    func saveFrame(_ displayID: CGDirectDisplayID? = nil) {
        guard let (_, space) = resolve(displayID) else { return }
        space.saveFrame(name: describe(space.camera))
        onChange?()
    }

    func goToFrame(at index: Int) {
        guard let (_, space) = resolve(nil) else { return }
        let frames = space.savedFrames
        guard frames.indices.contains(index) else { return }
        if space.goToFrame(id: frames[index].id) { relayout() }
    }

    func goToFrame(id: Int, on displayID: CGDirectDisplayID) {
        if spaces[displayID]?.goToFrame(id: id) == true { relayout() }
    }

    func removeFrame(id: Int, on displayID: CGDirectDisplayID) {
        spaces[displayID]?.removeFrame(id: id)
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
        for display in displays {
            guard let space = spaces[display.id] else { continue }
            var offset: CGFloat = 0
            let area = display.workArea
            for id in space.managedWindows {
                guard let window = tracker.windows[id] else { continue }
                if let frame = space.floating[id] {
                    window.setFrame(frame)
                } else if parked.contains(id) {
                    let size = window.frame?.size ?? CGSize(width: area.width * 0.5, height: area.height * 0.6)
                    let width = min(size.width, area.width - 80)
                    let height = min(size.height, area.height - 80)
                    window.setFrame(CGRect(x: area.minX + 40 + offset, y: area.minY + 30 + offset, width: width, height: height))
                    offset += 28
                }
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
