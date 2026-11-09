import AppKit
import ApplicationServices

/// Private but long-stable API (used by yabai, AeroSpace, Rectangle) that maps
/// an AX window element to its CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

extension AXUIElement {
    func value<T>(_ attribute: String) -> T? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &raw) == .success else { return nil }
        return raw as? T
    }

    @discardableResult
    func set(_ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, attribute as CFString, value) == .success
    }

    var windowID: CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(self, &id) == .success && id != 0 ? id : nil
    }

    var pid: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(self, &pid) == .success ? pid : nil
    }

    var role: String? { value(kAXRoleAttribute) }
}

final class AXWindow {
    let element: AXUIElement
    let id: CGWindowID
    let pid: pid_t

    init?(element: AXUIElement, pid: pid_t) {
        guard let id = element.windowID else { return nil }
        self.element = element
        self.id = id
        self.pid = pid
    }

    var app: NSRunningApplication? { NSRunningApplication(processIdentifier: pid) }
    var appName: String { app?.localizedName ?? "Window" }
    var title: String { element.value(kAXTitleAttribute) ?? "" }
    var subrole: String? { element.value(kAXSubroleAttribute) }
    var isMinimized: Bool { element.value(kAXMinimizedAttribute) ?? false }
    var isFullscreen: Bool { element.value("AXFullScreen") ?? false }

    var displayTitle: String {
        let title = title
        return title.isEmpty ? appName : title
    }

    /// Whether this looks like a regular document/app window worth managing.
    var isManageable: Bool {
        guard element.role == kAXWindowRole, subrole == kAXStandardWindowSubrole else { return false }
        guard !isMinimized, !isFullscreen, let frame, frame.width >= 60, frame.height >= 60 else { return false }
        return true
    }

    var frame: CGRect? {
        guard let positionValue: AXValue = element.value(kAXPositionAttribute),
              let sizeValue: AXValue = element.value(kAXSizeAttribute) else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue, .cgPoint, &position)
        AXValueGetValue(sizeValue, .cgSize, &size)
        return CGRect(origin: position, size: size)
    }

    func setPosition(_ point: CGPoint) {
        var point = point
        if let value = AXValueCreate(.cgPoint, &point) {
            element.set(kAXPositionAttribute, value)
        }
    }

    func setSize(_ size: CGSize) {
        var size = size
        if let value = AXValueCreate(.cgSize, &size) {
            element.set(kAXSizeAttribute, value)
        }
    }

    /// Position, then size, then position again: apps clamp the size against
    /// the screen at the old position, so the second move settles it.
    func setFrame(_ rect: CGRect) {
        let appElement = AXUIElementCreateApplication(pid)
        let enhanced: Bool = appElement.value("AXEnhancedUserInterface") ?? false
        if enhanced { appElement.set("AXEnhancedUserInterface", kCFBooleanFalse) }
        setPosition(rect.origin)
        setSize(rect.size)
        setPosition(rect.origin)
        if enhanced { appElement.set("AXEnhancedUserInterface", kCFBooleanTrue) }
    }

    func focus() {
        app?.activate()
        element.set(kAXMainAttribute, kCFBooleanTrue)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }
}

enum WindowServer {
    /// Front-most normal-layer window under `point` owned by another process.
    static func topWindow(at point: CGPoint) -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? pid_t) != ownPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.contains(point),
                  let number = info[kCGWindowNumber as String] as? CGWindowID else { continue }
            return number
        }
        return nil
    }

    /// True when the point is over a Finder desktop icon rather than bare wallpaper.
    static func isOverDesktopIcon(_ point: CGPoint) -> Bool {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
              let element, let role = element.role else { return false }
        return [kAXImageRole, kAXTextFieldRole, kAXStaticTextRole].contains(role)
    }
}

struct Display: Equatable {
    let id: CGDirectDisplayID
    let name: String
    /// Whole display, AX coordinates.
    let frame: CGRect
    /// Usable area minus menu bar and Dock, AX coordinates.
    let workArea: CGRect
}

enum ScreenGeometry {
    /// Height of the primary (menu bar) screen, the pivot between AppKit's
    /// bottom-left and the Accessibility API's top-left coordinates.
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func toAX(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func toAppKit(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func currentDisplays() -> [Display] {
        let menuBars = menuBarFrames()
        return NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let frame = toAX(screen.frame)
            var work = toAX(screen.visibleFrame)
            // visibleFrame can omit the menu bar on secondary displays, so
            // trim whatever menu bar the window server actually draws there.
            for bar in menuBars where bar.intersects(work) && abs(bar.minY - frame.minY) < 2 {
                let top = max(work.minY, bar.maxY)
                work = CGRect(x: work.minX, y: top, width: work.width, height: work.maxY - top)
            }
            return Display(id: number.uint32Value, name: screen.localizedName, frame: frame, workArea: work)
        }
    }

    private static func menuBarFrames() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let level = Int(CGWindowLevelForKey(.mainMenuWindow))
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == level,
                  (info[kCGWindowName as String] as? String) == "Menubar",
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
    }

    /// Cursor position in AX coordinates.
    static var mouseLocation: CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    static func isMostlyOffscreen(_ rect: CGRect, displays: [Display]) -> Bool {
        let visible = displays.reduce(CGFloat(0)) { total, display in
            let intersection = display.frame.intersection(rect)
            return total + (intersection.isNull ? 0 : intersection.width * intersection.height)
        }
        return visible < min(rect.width * rect.height * 0.25, 120 * 120)
    }
}
