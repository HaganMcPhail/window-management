import CoreGraphics

public typealias WindowID = UInt32

/// Windows stacked in one frame, with a tab bar across the top of `frame`.
public struct TabGroup: Equatable, Sendable {
    public let id: Int
    public internal(set) var windows: [WindowID]
    public internal(set) var active: WindowID
    /// Outer frame: tab bar plus window area, top-left-origin coordinates.
    public internal(set) var frame: CGRect

    public func barRect(height: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height)
    }

    public func windowRect(barHeight: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: frame.minY + barHeight, width: frame.width, height: max(0, frame.height - barHeight))
    }
}

public enum GroupRemoval: Equatable, Sendable {
    case notGrouped
    case removed(groupID: Int)
    /// Only one window was left, so the group went away; that window should
    /// take back the whole frame.
    case dissolved(remaining: WindowID, frame: CGRect)
}

public final class TabGroups {
    public let barHeight: CGFloat
    public private(set) var groups: [TabGroup] = []
    private var nextID = 1

    public init(barHeight: CGFloat = 28) {
        self.barHeight = barHeight
    }

    public func group(containing window: WindowID) -> TabGroup? {
        groups.first { $0.windows.contains(window) }
    }

    public func group(id: Int) -> TabGroup? {
        groups.first { $0.id == id }
    }

    /// Adds `window` as a tab next to `target`. When `target` is not grouped yet,
    /// a new group takes over `targetFrame` (the target's current window frame).
    /// Returns the group and, if `window` left another group that dissolved, that removal.
    @discardableResult
    public func join(_ window: WindowID, with target: WindowID, targetFrame: CGRect) -> (group: TabGroup, removal: GroupRemoval)? {
        guard window != target else { return nil }
        if let current = group(containing: window), current.windows.contains(target) { return nil }
        let removal = remove(window)
        if let index = index(containing: target) {
            groups[index].windows.append(window)
            groups[index].active = window
            return (groups[index], removal)
        }
        let group = TabGroup(id: nextID, windows: [target, window], active: window, frame: targetFrame)
        nextID += 1
        groups.append(group)
        return (group, removal)
    }

    /// Moves every window of group `groupID` into `target`'s group (or a new one).
    @discardableResult
    public func merge(_ groupID: Int, with target: WindowID, targetFrame: CGRect) -> TabGroup? {
        guard let source = group(id: groupID), !source.windows.contains(target) else { return nil }
        var result: TabGroup?
        for window in source.windows {
            result = join(window, with: target, targetFrame: targetFrame)?.group ?? result
        }
        if let resultID = result?.id, let index = groups.firstIndex(where: { $0.id == resultID }) {
            groups[index].active = source.active
            result = groups[index]
        }
        return result
    }

    @discardableResult
    public func remove(_ window: WindowID) -> GroupRemoval {
        guard let index = index(containing: window) else { return .notGrouped }
        groups[index].windows.removeAll { $0 == window }
        let group = groups[index]
        if group.windows.count == 1, let remaining = group.windows.first {
            groups.remove(at: index)
            return .dissolved(remaining: remaining, frame: group.frame)
        }
        if group.active == window, let first = group.windows.first {
            groups[index].active = first
        }
        return .removed(groupID: group.id)
    }

    public func activate(_ window: WindowID) {
        guard let index = index(containing: window) else { return }
        groups[index].active = window
    }

    /// Steps the active tab forward/backward, wrapping around.
    @discardableResult
    public func cycle(groupOf window: WindowID, by offset: Int) -> WindowID? {
        guard let index = index(containing: window),
              let position = groups[index].windows.firstIndex(of: groups[index].active) else { return nil }
        let count = groups[index].windows.count
        let next = groups[index].windows[((position + offset) % count + count) % count]
        groups[index].active = next
        return next
    }

    public func setFrame(_ frame: CGRect, of groupID: Int) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[index].frame = frame
    }

    /// Outer group frame for a window the user resized directly.
    public func outerFrame(forWindowFrame frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: frame.minY - barHeight, width: frame.width, height: frame.height + barHeight)
    }

    private func index(containing window: WindowID) -> Int? {
        groups.firstIndex { $0.windows.contains(window) }
    }
}

public enum PickDirection: Sendable {
    case left, right, up, down
}

/// Choosing which window to tab with, from a list.
public enum WindowPicker {
    /// Moves through `count` rows, wrapping at either end.
    public static func step(from index: Int, by offset: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index + offset) % count + count) % count
    }
}
