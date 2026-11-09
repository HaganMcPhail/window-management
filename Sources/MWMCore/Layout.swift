import CoreGraphics

public struct LayoutOptions: Sendable {
    public var gap: CGFloat = 8
    public var tabBarHeight: CGFloat = 26
    /// Tiles smaller than this collapse into an app icon.
    public var minTileSize = CGSize(width: 220, height: 140)

    public init() {}
}

public struct Tile: Equatable {
    public let nodeID: Int
    public let isDesktop: Bool
    public let rect: CGRect
    /// Where the active window goes (below the tab bar when there is one).
    public let windowRect: CGRect
    public let tabBarRect: CGRect?
    public let windows: [WindowID]
    public let activeWindow: WindowID?
    public let isIcon: Bool
}

/// Rects use top-left-origin global coordinates (the Accessibility API's).
public struct LayoutResult {
    public let screen: CGRect
    public let rootID: Int
    public internal(set) var nodeRects: [Int: CGRect] = [:]
    public internal(set) var tiles: [Tile] = []
    /// Scaled frames for floating windows while the desktop tile is visible.
    public internal(set) var floatingFrames: [WindowID: CGRect] = [:]
    public internal(set) var desktopRect: CGRect?
    public internal(set) var visibleWindows: Set<WindowID> = []

    public func tile(at point: CGPoint) -> Tile? {
        tiles.first { $0.rect.contains(point) }
    }

    public func tile(for window: WindowID) -> Tile? {
        tiles.first { $0.windows.contains(window) }
    }

    public func tile(nodeID: Int) -> Tile? {
        tiles.first { $0.nodeID == nodeID }
    }

    /// Converts a frame shown inside the scaled desktop tile back to full-desktop space.
    public func desktopSpace(_ frame: CGRect) -> CGRect? {
        guard let desktopRect else { return nil }
        return Geometry.map(frame, from: desktopRect, to: screen)
    }
}

public enum Geometry {
    /// Maps `frame` proportionally from rect `source` into rect `target`.
    public static func map(_ frame: CGRect, from source: CGRect, to target: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return frame }
        let sx = target.width / source.width
        let sy = target.height / source.height
        return CGRect(
            x: target.minX + (frame.minX - source.minX) * sx,
            y: target.minY + (frame.minY - source.minY) * sy,
            width: frame.width * sx,
            height: frame.height * sy
        )
    }
}

extension Workspace {
    /// Lays out the camera's subtree (or `top`) so that it fills `screen`.
    public func layout(screen: CGRect, options: LayoutOptions = LayoutOptions(), top: Node? = nil) -> LayoutResult {
        let top = top ?? camera
        var result = LayoutResult(screen: screen, rootID: top.id)
        let outer = top.isDesktop ? screen : screen.insetBy(dx: options.gap / 2, dy: options.gap / 2)
        place(top, in: outer, isTop: true, options: options, into: &result)
        return result
    }

    private func place(_ node: Node, in rect: CGRect, isTop: Bool, options: LayoutOptions, into result: inout LayoutResult) {
        result.nodeRects[node.id] = rect
        switch node.kind {
        case .split(let axis):
            let total = node.weights.reduce(0, +)
            guard total > 0 else { return }
            let length = axis == .horizontal ? rect.width : rect.height
            var offset: CGFloat = 0
            for (child, weight) in zip(node.children, node.weights) {
                let size = (length * CGFloat(weight / total)).rounded()
                let childRect: CGRect
                if axis == .horizontal {
                    childRect = CGRect(x: rect.minX + offset, y: rect.minY, width: size, height: rect.height)
                } else {
                    childRect = CGRect(x: rect.minX, y: rect.minY + offset, width: rect.width, height: size)
                }
                offset += size
                place(child, in: childRect, isTop: false, options: options, into: &result)
            }
        case .tabs:
            let tileRect = rect.insetBy(dx: options.gap / 2, dy: options.gap / 2)
            let isIcon = tileRect.width < options.minTileSize.width || tileRect.height < options.minTileSize.height
            var windowRect = tileRect
            var tabBar: CGRect?
            if node.windows.count > 1 {
                tabBar = CGRect(x: tileRect.minX, y: tileRect.minY, width: tileRect.width, height: options.tabBarHeight)
                windowRect = CGRect(
                    x: tileRect.minX,
                    y: tileRect.minY + options.tabBarHeight,
                    width: tileRect.width,
                    height: max(0, tileRect.height - options.tabBarHeight)
                )
            }
            result.nodeRects[node.id] = tileRect
            result.tiles.append(Tile(
                nodeID: node.id,
                isDesktop: false,
                rect: tileRect,
                windowRect: windowRect,
                tabBarRect: isIcon ? nil : tabBar,
                windows: node.windows,
                activeWindow: node.activeWindow,
                isIcon: isIcon
            ))
            if !isIcon, let active = node.activeWindow {
                result.visibleWindows.insert(active)
            }
        case .desktop:
            let tileRect = isTop ? rect : rect.insetBy(dx: options.gap / 2, dy: options.gap / 2)
            let isIcon = !isTop && (tileRect.width < options.minTileSize.width || tileRect.height < options.minTileSize.height)
            result.nodeRects[node.id] = tileRect
            result.tiles.append(Tile(
                nodeID: node.id,
                isDesktop: true,
                rect: tileRect,
                windowRect: tileRect,
                tabBarRect: nil,
                windows: [],
                activeWindow: nil,
                isIcon: isIcon
            ))
            if !isIcon {
                result.desktopRect = tileRect
                for (window, frame) in floating {
                    result.floatingFrames[window] = Geometry.map(frame, from: result.screen, to: tileRect)
                    result.visibleWindows.insert(window)
                }
            }
        }
    }

    /// The largest view below the camera in which `nodeID` is big enough to
    /// show its window instead of an icon.
    public func readableView(for nodeID: Int, screen: CGRect, options: LayoutOptions = LayoutOptions()) -> Node? {
        guard let target = node(id: nodeID) else { return nil }
        var path = [target]
        for ancestor in target.ancestors {
            if ancestor === camera { break }
            path.insert(ancestor, at: 0)
        }
        for candidate in path {
            let trial = layout(screen: screen, options: options, top: candidate)
            if let tile = trial.tile(nodeID: nodeID), !tile.isIcon {
                return candidate
            }
        }
        return target
    }

    /// Updates split weights after the user drags a docked window's edge.
    @discardableResult
    public func applyResize(of window: WindowID, to actual: CGRect, layout: LayoutResult) -> Bool {
        guard let tile = layout.tile(for: window), let leaf = node(id: tile.nodeID) else { return false }
        let old = tile.windowRect
        var changed = false
        for edge in Edge.allCases {
            let delta: CGFloat
            switch edge {
            case .left: delta = old.minX - actual.minX
            case .right: delta = actual.maxX - old.maxX
            case .top: delta = old.minY - actual.minY
            case .bottom: delta = actual.maxY - old.maxY
            }
            guard abs(delta) >= 4 else { continue }
            var current = leaf
            while current !== camera, let parent = current.parent {
                if parent.axis == edge.axis, let index = parent.children.firstIndex(where: { $0 === current }) {
                    let neighbor = edge.isLeading ? index - 1 : index + 1
                    if parent.children.indices.contains(neighbor), let parentRect = layout.nodeRects[parent.id] {
                        let length = edge.axis == .horizontal ? parentRect.width : parentRect.height
                        guard length > 0 else { break }
                        var weights = parent.weights
                        let total = weights.reduce(0, +)
                        let minimum = total * 0.05
                        var dw = Double(delta / length) * total
                        dw = min(dw, weights[neighbor] - minimum)
                        dw = max(dw, minimum - weights[index])
                        weights[index] += dw
                        weights[neighbor] -= dw
                        setWeights(weights, of: parent)
                        changed = true
                        break
                    }
                }
                current = parent
            }
        }
        return changed
    }
}
