import CoreGraphics

public typealias WindowID = UInt32

public enum Axis: Equatable, Sendable {
    /// Children laid out left to right.
    case horizontal
    /// Children laid out top to bottom.
    case vertical

    public var flipped: Axis { self == .horizontal ? .vertical : .horizontal }
}

public enum Edge: Equatable, Sendable, CaseIterable {
    case left, right, top, bottom

    public var axis: Axis { (self == .left || self == .right) ? .horizontal : .vertical }
    /// Whether a node inserted on this edge goes before its neighbour.
    public var isLeading: Bool { self == .left || self == .top }
}

public final class Node {
    public enum Kind: Equatable {
        case split(Axis)
        case tabs
        case desktop
    }

    public let id: Int
    public internal(set) var kind: Kind
    public internal(set) weak var parent: Node?
    public internal(set) var children: [Node] = []
    public internal(set) var weights: [Double] = []
    public internal(set) var windows: [WindowID] = []
    public internal(set) var activeIndex: Int = 0

    init(id: Int, kind: Kind) {
        self.id = id
        self.kind = kind
    }

    public var isLeaf: Bool {
        if case .split = kind { return false }
        return true
    }

    public var isDesktop: Bool { kind == .desktop }

    public var axis: Axis? {
        if case .split(let axis) = kind { return axis }
        return nil
    }

    public var activeWindow: WindowID? {
        windows.isEmpty ? nil : windows[min(activeIndex, windows.count - 1)]
    }

    public var ancestors: [Node] {
        var result: [Node] = []
        var node = parent
        while let current = node {
            result.append(current)
            node = current.parent
        }
        return result
    }

    public func isDescendant(of other: Node) -> Bool {
        self === other || ancestors.contains { $0 === other }
    }

    public var depth: Int { ancestors.count }

    /// Leaves in this subtree, in layout order.
    public var leaves: [Node] {
        isLeaf ? [self] : children.flatMap(\.leaves)
    }

    public var allNodes: [Node] {
        [self] + children.flatMap(\.allNodes)
    }

    func insertChild(_ child: Node, at index: Int, weight: Double) {
        child.parent = self
        children.insert(child, at: index)
        weights.insert(weight, at: index)
    }

    func removeChild(at index: Int) {
        children[index].parent = nil
        children.remove(at: index)
        weights.remove(at: index)
    }

    func replaceChild(_ old: Node, with new: Node) {
        guard let index = children.firstIndex(where: { $0 === old }) else { return }
        old.parent = nil
        new.parent = self
        children[index] = new
    }
}
