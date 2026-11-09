import CoreGraphics

/// Rects use top-left-origin global coordinates (the Accessibility API's).
public enum SnapCommand: Equatable, Sendable {
    case left, right, top, bottom, fill
}

public enum SnapPosition: Equatable, Sendable {
    case leftHalf, leftThird, leftTwoThirds, rightHalf, rightThird, rightTwoThirds, topHalf, bottomHalf, fill

    public func rect(in area: CGRect) -> CGRect {
        let halfWidth = (area.width / 2).rounded()
        let halfHeight = (area.height / 2).rounded()
        let third = (area.width / 3).rounded()
        let twoThirds = (area.width * 2 / 3).rounded()
        switch self {
        case .leftHalf: return CGRect(x: area.minX, y: area.minY, width: halfWidth, height: area.height)
        case .rightHalf: return CGRect(x: area.maxX - halfWidth, y: area.minY, width: halfWidth, height: area.height)
        case .leftThird: return CGRect(x: area.minX, y: area.minY, width: third, height: area.height)
        case .rightThird: return CGRect(x: area.maxX - third, y: area.minY, width: third, height: area.height)
        case .leftTwoThirds: return CGRect(x: area.minX, y: area.minY, width: twoThirds, height: area.height)
        case .rightTwoThirds: return CGRect(x: area.maxX - twoThirds, y: area.minY, width: twoThirds, height: area.height)
        case .topHalf: return CGRect(x: area.minX, y: area.minY, width: area.width, height: halfHeight)
        case .bottomHalf: return CGRect(x: area.minX, y: area.maxY - halfHeight, width: area.width, height: halfHeight)
        case .fill: return area
        }
    }
}

public enum Snap {
    /// Where a command puts the window. Pressing left/right again while the
    /// window still sits where the previous press put it steps
    /// half -> third -> two-thirds -> half.
    /// `previous` is the position the last press on this window produced.
    public static func position(
        for command: SnapCommand,
        current frame: CGRect,
        in area: CGRect,
        previous: SnapPosition? = nil,
        previousFrame: CGRect? = nil
    ) -> SnapPosition {
        func isAt(_ position: SnapPosition) -> Bool {
            if previous == position, let previousFrame, approximatelyEqual(frame, previousFrame) { return true }
            return approximatelyEqual(frame, position.rect(in: area))
        }
        switch command {
        case .left:
            if isAt(.leftHalf) { return .leftThird }
            if isAt(.leftThird) { return .leftTwoThirds }
            return .leftHalf
        case .right:
            if isAt(.rightHalf) { return .rightThird }
            if isAt(.rightThird) { return .rightTwoThirds }
            return .rightHalf
        case .top: return .topHalf
        case .bottom: return .bottomHalf
        case .fill: return .fill
        }
    }

    public static func approximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 3) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}

public enum Direction: Sendable {
    case left, right
}

public enum Displays {
    /// Index of the screen showing most of `rect`, else the one nearest its centre.
    public static func bestScreen(for rect: CGRect, among screens: [CGRect]) -> Int? {
        guard !screens.isEmpty else { return nil }
        let areas = screens.map { screen -> CGFloat in
            let overlap = screen.intersection(rect)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        if let best = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[best] > 0 {
            return best
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return screens.indices.min { distance(center, screens[$0]) < distance(center, screens[$1]) }
    }

    /// The nearest screen whose centre lies left/right of screen `index`'s centre.
    public static func neighbor(of index: Int, toThe direction: Direction, among screens: [CGRect]) -> Int? {
        guard screens.indices.contains(index) else { return nil }
        let origin = screens[index]
        let candidates = screens.indices.filter { other in
            other != index && (direction == .left ? screens[other].midX < origin.midX : screens[other].midX > origin.midX)
        }
        return candidates.min { a, b in
            let da = abs(screens[a].midX - origin.midX) + abs(screens[a].midY - origin.midY) * 0.25
            let db = abs(screens[b].midX - origin.midX) + abs(screens[b].midY - origin.midY) * 0.25
            return da < db
        }
    }

    /// Carries a frame to another screen, keeping its relative position and
    /// size, so a left-half window stays a left half.
    public static func transfer(_ frame: CGRect, from source: CGRect, to target: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return frame }
        let sx = target.width / source.width
        let sy = target.height / source.height
        var result = CGRect(
            x: target.minX + (frame.minX - source.minX) * sx,
            y: target.minY + (frame.minY - source.minY) * sy,
            width: min(frame.width * sx, target.width),
            height: min(frame.height * sy, target.height)
        )
        result.origin.x = min(max(result.minX, target.minX), target.maxX - result.width)
        result.origin.y = min(max(result.minY, target.minY), target.maxY - result.height)
        return result.integral
    }

    private static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }
}
