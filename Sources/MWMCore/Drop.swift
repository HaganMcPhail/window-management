import CoreGraphics

public enum DropAction: Equatable, Sendable {
    /// Leave (or pull) the window out onto the desktop.
    case float
    case tab(leafID: Int)
    case split(targetID: Int, edge: Edge)
    /// A strip spanning the whole current view.
    case wrapView(edge: Edge)
}

public struct DropTarget: Equatable, Sendable {
    public let action: DropAction
    /// Where the window would land, for the drop preview.
    public let preview: CGRect?
}

public struct DropOptions: Sendable {
    /// Distance from a screen edge that counts as "span the whole view".
    public var screenEdgeBand: CGFloat = 6
    /// Fraction of a window tile, from each edge, that docks beside it.
    public var tileEdgeFraction: CGFloat = 0.25
    /// Distance from a desktop tile edge that docks beside it.
    public var desktopEdgeBand: CGFloat = 48
    public var wrapFraction: Double = 1.0 / 3.0

    public init() {}
}

extension Workspace {
    public func dropTarget(
        for window: WindowID,
        at point: CGPoint,
        layout: LayoutResult,
        options: DropOptions = DropOptions()
    ) -> DropTarget? {
        let ownLeaf = leaf(for: window)
        let soleWindowOfOwnLeaf = ownLeaf.map { $0.windows == [window] } ?? false
        return resolveDrop(ownLeaf: ownLeaf, movesWholeLeaf: soleWindowOfOwnLeaf, at: point, layout: layout, options: options)
    }

    /// Drop target for dragging a whole tab group (by its tab bar). Pass nil
    /// for `leafID` when the group lives in another workspace.
    public func dropTarget(
        forGroup leafID: Int?,
        at point: CGPoint,
        layout: LayoutResult,
        options: DropOptions = DropOptions()
    ) -> DropTarget? {
        let ownLeaf = leafID.flatMap { node(id: $0) }
        return resolveDrop(ownLeaf: ownLeaf, movesWholeLeaf: true, at: point, layout: layout, options: options)
    }

    /// Moves a group of windows as one tile. Works whether the windows are
    /// still docked here, or were already removed from another workspace.
    /// `.float` ungroups them, using `floatingFrames` (on-screen frames).
    @discardableResult
    public func applyGroupDrop(
        _ action: DropAction,
        windows: [WindowID],
        active: WindowID?,
        floatingFrames: [CGRect],
        layout: LayoutResult,
        options: DropOptions = DropOptions()
    ) -> Bool {
        guard let first = windows.first else { return false }
        switch action {
        case .float:
            for (window, frame) in zip(windows, floatingFrames) {
                undock(window, frame: layout.desktopSpace(frame) ?? frame)
            }
            return true
        case .tab(let leafID):
            var landed = false
            for window in windows {
                landed = tab(window, into: leafID) || landed
            }
            if let active { activate(active) }
            return landed
        case .split, .wrapView:
            let docked: Bool
            if case .split(let targetID, let edge) = action {
                docked = dock(first, beside: targetID, edge: edge)
            } else if case .wrapView(let edge) = action {
                docked = dockWrappingCamera(first, edge: edge, fraction: options.wrapFraction)
            } else {
                docked = false
            }
            guard docked, let newLeaf = leaf(for: first) else { return false }
            for window in windows.dropFirst() {
                tab(window, into: newLeaf.id)
            }
            if let active { activate(active) }
            return true
        }
    }

    private func resolveDrop(
        ownLeaf: Node?,
        movesWholeLeaf soleWindowOfOwnLeaf: Bool,
        at point: CGPoint,
        layout: LayoutResult,
        options: DropOptions
    ) -> DropTarget? {
        let screen = layout.screen

        if let edge = screenEdge(at: point, screen: screen, band: options.screenEdgeBand) {
            if soleWindowOfOwnLeaf, ownLeaf === camera { return nil }
            return DropTarget(
                action: .wrapView(edge: edge),
                preview: slice(screen.insetBy(dx: 4, dy: 4), edge: edge, fraction: CGFloat(options.wrapFraction))
            )
        }

        guard let tile = layout.tile(at: point) else { return nil }
        let rect = tile.rect

        if tile.isDesktop {
            if let edge = nearestEdge(of: rect, to: point, maxDistance: options.desktopEdgeBand) {
                return DropTarget(action: .split(targetID: tile.nodeID, edge: edge), preview: slice(rect, edge: edge, fraction: 0.5))
            }
            return DropTarget(action: .float, preview: nil)
        }

        let isOwnTile = ownLeaf?.id == tile.nodeID
        let band = min(rect.width, rect.height) * options.tileEdgeFraction
        if let edge = nearestEdge(of: rect, to: point, maxDistance: band) {
            if isOwnTile, soleWindowOfOwnLeaf { return nil }
            return DropTarget(action: .split(targetID: tile.nodeID, edge: edge), preview: slice(rect, edge: edge, fraction: 0.5))
        }
        if isOwnTile { return nil }
        return DropTarget(action: .tab(leafID: tile.nodeID), preview: rect)
    }

    /// Applies a drop. `frame` is the window's current on-screen frame, used
    /// when it ends up floating.
    @discardableResult
    public func applyDrop(
        _ action: DropAction,
        window: WindowID,
        frame: CGRect,
        layout: LayoutResult,
        options: DropOptions = DropOptions()
    ) -> Bool {
        switch action {
        case .float:
            let desktopFrame = layout.desktopSpace(frame) ?? frame
            if isFloating(window) {
                setFloatingFrame(window, frame: desktopFrame)
            } else {
                undock(window, frame: desktopFrame)
            }
            return true
        case .tab(let leafID):
            return tab(window, into: leafID)
        case .split(let targetID, let edge):
            return dock(window, beside: targetID, edge: edge)
        case .wrapView(let edge):
            return dockWrappingCamera(window, edge: edge, fraction: options.wrapFraction)
        }
    }

    private func screenEdge(at point: CGPoint, screen: CGRect, band: CGFloat) -> Edge? {
        // The top edge only triggers when the cursor is pushed into the menu bar,
        // since title bars are grabbed near the top of the screen all the time.
        if point.y <= screen.minY + 1 { return .top }
        if point.y >= screen.maxY - band { return .bottom }
        if point.x <= screen.minX + band { return .left }
        if point.x >= screen.maxX - band { return .right }
        return nil
    }

    private func nearestEdge(of rect: CGRect, to point: CGPoint, maxDistance: CGFloat) -> Edge? {
        let distances: [(Edge, CGFloat)] = [
            (.left, point.x - rect.minX),
            (.right, rect.maxX - point.x),
            (.top, point.y - rect.minY),
            (.bottom, rect.maxY - point.y),
        ]
        guard let nearest = distances.min(by: { $0.1 < $1.1 }), nearest.1 <= maxDistance else { return nil }
        return nearest.0
    }

    private func slice(_ rect: CGRect, edge: Edge, fraction: CGFloat) -> CGRect {
        switch edge {
        case .left: return CGRect(x: rect.minX, y: rect.minY, width: rect.width * fraction, height: rect.height)
        case .right: return CGRect(x: rect.maxX - rect.width * fraction, y: rect.minY, width: rect.width * fraction, height: rect.height)
        case .top: return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * fraction)
        case .bottom: return CGRect(x: rect.minX, y: rect.maxY - rect.height * fraction, width: rect.width, height: rect.height * fraction)
        }
    }
}
