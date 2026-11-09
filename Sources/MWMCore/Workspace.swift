import CoreGraphics

public struct SavedFrame: Equatable, Sendable {
    public let id: Int
    public var name: String
    public internal(set) var nodeID: Int
}

/// The docking tree, the floating windows on the desktop, and the camera
/// (the node currently scaled to fill the screen).
public final class Workspace {
    public private(set) var root: Node
    public let desktop: Node
    public private(set) var camera: Node
    /// Floating windows keyed by window, with frames in "full desktop" space:
    /// where the window sits when the desktop fills the whole screen.
    public private(set) var floating: [WindowID: CGRect] = [:]
    public private(set) var savedFrames: [SavedFrame] = []

    private var nextNodeID = 1
    private var nextFrameID = 1
    private var backStack: [Int] = []
    private var forwardStack: [Int] = []
    private var zoomTrail: [Int] = []

    public init() {
        desktop = Node(id: 0, kind: .desktop)
        root = desktop
        camera = desktop
    }

    // MARK: Lookup

    public func node(id: Int) -> Node? {
        root.allNodes.first { $0.id == id }
    }

    public func leaf(for window: WindowID) -> Node? {
        root.leaves.first { $0.windows.contains(window) }
    }

    public var dockedWindows: [WindowID] {
        root.leaves.flatMap(\.windows)
    }

    public var managedWindows: Set<WindowID> {
        Set(dockedWindows).union(floating.keys)
    }

    public func contains(_ window: WindowID) -> Bool {
        floating[window] != nil || leaf(for: window) != nil
    }

    public func isFloating(_ window: WindowID) -> Bool {
        floating[window] != nil
    }

    public var canGoBack: Bool { backStack.contains { node(id: $0) != nil } }
    public var canGoForward: Bool { forwardStack.contains { node(id: $0) != nil } }

    // MARK: Floating windows

    public func addFloating(_ window: WindowID, frame: CGRect) {
        detach(window)
        floating[window] = frame
    }

    public func setFloatingFrame(_ window: WindowID, frame: CGRect) {
        guard floating[window] != nil else { return }
        floating[window] = frame
    }

    // MARK: Docking

    /// Removes a window from wherever it lives (closed, or about to move).
    public func remove(_ window: WindowID) {
        detach(window)
    }

    /// Adds `window` as a tab of the tab-group leaf `leafID`.
    @discardableResult
    public func tab(_ window: WindowID, into leafID: Int) -> Bool {
        guard let target = node(id: leafID), target.kind == .tabs, !target.windows.contains(window) else {
            return false
        }
        detach(window)
        guard target.parent != nil || target === root else { return false }
        target.windows.append(window)
        target.activeIndex = target.windows.count - 1
        return true
    }

    /// Docks `window` in a new tile on `edge` of node `targetID`. Inserts a
    /// sibling when the parent already splits along that axis, otherwise nests.
    @discardableResult
    public func dock(_ window: WindowID, beside targetID: Int, edge: Edge, fraction: Double = 0.5) -> Bool {
        guard let initial = node(id: targetID) else { return false }
        let targetWasCamera = initial === camera
        detach(window)
        let target: Node
        if targetWasCamera {
            target = camera
        } else if initial.parent != nil || initial === root {
            target = initial
        } else {
            return false
        }
        let leaf = makeNode(.tabs)
        leaf.windows = [window]
        insert(leaf, beside: target, edge: edge, fraction: fraction)
        return true
    }

    /// Docks `window` in a strip spanning the whole current view.
    @discardableResult
    public func dockWrappingCamera(_ window: WindowID, edge: Edge, fraction: Double = 1.0 / 3.0) -> Bool {
        dock(window, beside: camera.id, edge: edge, fraction: fraction)
    }

    public func undock(_ window: WindowID, frame: CGRect) {
        addFloating(window, frame: frame)
    }

    /// Makes `window` the visible tab in its group.
    public func activate(_ window: WindowID) {
        guard let leaf = leaf(for: window), let index = leaf.windows.firstIndex(of: window) else { return }
        leaf.activeIndex = index
    }

    /// Flips the split direction of the split containing `nodeID`
    /// (or of `nodeID` itself when it is a split).
    @discardableResult
    public func rotateSplit(containing nodeID: Int) -> Bool {
        guard let start = node(id: nodeID) else { return false }
        let split = start.axis != nil ? start : start.parent
        guard let split, let axis = split.axis else { return false }
        split.kind = .split(axis.flipped)
        return true
    }

    // MARK: Navigation

    public func navigate(to target: Node) {
        guard target !== camera, target === root || target.parent != nil else { return }
        backStack.append(camera.id)
        forwardStack.removeAll()
        camera = target
    }

    @discardableResult
    public func back() -> Bool {
        while let id = backStack.popLast() {
            if let target = node(id: id), target !== camera {
                forwardStack.append(camera.id)
                camera = target
                return true
            }
        }
        return false
    }

    @discardableResult
    public func forward() -> Bool {
        while let id = forwardStack.popLast() {
            if let target = node(id: id), target !== camera {
                backStack.append(camera.id)
                camera = target
                return true
            }
        }
        return false
    }

    public func overview() {
        navigate(to: root)
    }

    @discardableResult
    public func zoomOut() -> Bool {
        guard let parent = camera.parent else { return false }
        zoomTrail.append(camera.id)
        navigate(to: parent)
        return true
    }

    /// Steps one level deeper: back toward where a previous zoom-out came
    /// from, else toward `anchor` (e.g. the focused window's tile).
    @discardableResult
    public func zoomIn(toward anchor: Node? = nil) -> Bool {
        guard !camera.isLeaf, !camera.children.isEmpty else { return false }
        var goal: Node?
        while let id = zoomTrail.last {
            if let candidate = node(id: id), candidate !== camera, candidate.isDescendant(of: camera) {
                goal = candidate
                break
            }
            zoomTrail.removeLast()
        }
        if goal == nil, let anchor, anchor !== camera, anchor.isDescendant(of: camera) {
            goal = anchor
        }
        let destination = goal ?? camera.children[0]
        guard let child = camera.children.first(where: { destination.isDescendant(of: $0) }) else { return false }
        if child.id == zoomTrail.last { zoomTrail.removeLast() }
        navigate(to: child)
        return true
    }

    /// Zooms one level into whichever child of the camera contains `point`.
    @discardableResult
    public func zoomIn(at point: CGPoint, layout: LayoutResult) -> Bool {
        guard !camera.isLeaf else { return false }
        for child in camera.children {
            if let rect = layout.nodeRects[child.id], rect.contains(point) {
                zoomTrail.removeAll()
                navigate(to: child)
                return true
            }
        }
        return false
    }

    /// Double-click behaviour: focus a tile, or go back if it is already focused.
    public func toggleFocus(_ target: Node) {
        if camera === target {
            if !back(), let parent = camera.parent {
                navigate(to: parent)
            }
        } else {
            navigate(to: target)
        }
    }

    // MARK: Saved frames

    @discardableResult
    public func saveFrame(name: String) -> SavedFrame {
        let frame = SavedFrame(id: nextFrameID, name: name, nodeID: camera.id)
        nextFrameID += 1
        savedFrames.append(frame)
        return frame
    }

    public func removeFrame(id: Int) {
        savedFrames.removeAll { $0.id == id }
    }

    @discardableResult
    public func goToFrame(id: Int) -> Bool {
        guard let frame = savedFrames.first(where: { $0.id == id }), let target = node(id: frame.nodeID) else {
            return false
        }
        navigate(to: target)
        return true
    }

    // MARK: Tree surgery

    func makeNode(_ kind: Node.Kind) -> Node {
        let node = Node(id: nextNodeID, kind: kind)
        nextNodeID += 1
        return node
    }

    private func detach(_ window: WindowID) {
        floating[window] = nil
        guard let leaf = leaf(for: window), let index = leaf.windows.firstIndex(of: window) else { return }
        leaf.windows.remove(at: index)
        if leaf.activeIndex >= index, leaf.activeIndex > 0 {
            leaf.activeIndex -= 1
        }
        if leaf.windows.isEmpty {
            removeNode(leaf)
        }
    }

    private func removeNode(_ node: Node) {
        guard let parent = node.parent, let index = parent.children.firstIndex(where: { $0 === node }) else { return }
        if camera.isDescendant(of: node) {
            camera = parent
        }
        parent.removeChild(at: index)
        redirect(from: node.id, to: parent.id)
        collapse(parent)
    }

    /// Replaces a split that has a single child with that child.
    private func collapse(_ split: Node) {
        guard split.axis != nil, split.children.count == 1 else { return }
        let only = split.children[0]
        split.removeChild(at: 0)
        if let grandparent = split.parent {
            grandparent.replaceChild(split, with: only)
        } else {
            only.parent = nil
            root = only
        }
        if camera === split {
            camera = only
        }
        redirect(from: split.id, to: only.id)
    }

    private func insert(_ new: Node, beside target: Node, edge: Edge, fraction: Double) {
        let fraction = min(max(fraction, 0.1), 0.9)
        if target !== camera, let parent = target.parent, parent.axis == edge.axis,
           let index = parent.children.firstIndex(where: { $0 === target }) {
            let weight = parent.weights[index]
            parent.weights[index] = weight * (1 - fraction)
            parent.insertChild(new, at: edge.isLeading ? index : index + 1, weight: weight * fraction)
            return
        }
        let split = makeNode(.split(edge.axis))
        if let parent = target.parent {
            parent.replaceChild(target, with: split)
        } else {
            root = split
        }
        if edge.isLeading {
            split.insertChild(new, at: 0, weight: fraction)
            split.insertChild(target, at: 1, weight: 1 - fraction)
        } else {
            split.insertChild(target, at: 0, weight: 1 - fraction)
            split.insertChild(new, at: 1, weight: fraction)
        }
        if camera === target {
            camera = split
        }
    }

    private func redirect(from oldID: Int, to newID: Int) {
        backStack = backStack.map { $0 == oldID ? newID : $0 }
        forwardStack = forwardStack.map { $0 == oldID ? newID : $0 }
        zoomTrail = zoomTrail.map { $0 == oldID ? newID : $0 }
        for index in savedFrames.indices where savedFrames[index].nodeID == oldID {
            savedFrames[index].nodeID = newID
        }
    }

    func setWeights(_ weights: [Double], of node: Node) {
        node.weights = weights
    }
}
