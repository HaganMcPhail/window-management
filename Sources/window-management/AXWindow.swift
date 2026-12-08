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
}

struct AXWindow {
    let element: AXUIElement
    let id: CGWindowID
    let pid: pid_t

    /// The focused window of the frontmost app.
    static func focused() -> AXWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        guard let element: AXUIElement = AXUIElementCreateApplication(pid).value(kAXFocusedWindowAttribute) else {
            return nil
        }
        return AXWindow(element: element, pid: pid)
    }

    static func find(_ id: CGWindowID, pid: pid_t) -> AXWindow? {
        let elements: [AXUIElement] = AXUIElementCreateApplication(pid).value(kAXWindowsAttribute) ?? []
        return elements.lazy.compactMap { AXWindow(element: $0, pid: pid) }.first { $0.id == id }
    }

    init?(element: AXUIElement, pid: pid_t) {
        var id: CGWindowID = 0
        guard _AXUIElementGetWindow(element, &id) == .success, id != 0 else { return nil }
        self.element = element
        self.id = id
        self.pid = pid
    }

    var app: NSRunningApplication? { NSRunningApplication(processIdentifier: pid) }
    var appName: String { app?.localizedName ?? "Window" }

    var title: String {
        let title: String = element.value(kAXTitleAttribute) ?? ""
        return title.isEmpty ? appName : title
    }

    /// Ordinary document/app windows, as opposed to dialogs, panels and helpers.
    var isStandard: Bool {
        let subrole: String? = element.value(kAXSubroleAttribute)
        return subrole == kAXStandardWindowSubrole as String
    }

    func raise() {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    func focus() {
        app?.activate()
        element.set(kAXMainAttribute, kCFBooleanTrue)
        raise()
    }

    func setPosition(_ point: CGPoint) {
        var point = point
        if let value = AXValueCreate(.cgPoint, &point) {
            element.set(kAXPositionAttribute, value)
        }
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

    /// Position, then size, then position again: apps clamp the size against
    /// the screen at the old position, so the second move settles it (this
    /// matters when moving between displays of different sizes).
    func setFrame(_ rect: CGRect) {
        let appElement = AXUIElementCreateApplication(pid)
        let enhanced: Bool = appElement.value("AXEnhancedUserInterface") ?? false
        if enhanced { appElement.set("AXEnhancedUserInterface", kCFBooleanFalse) }
        var origin = rect.origin
        var size = rect.size
        if let position = AXValueCreate(.cgPoint, &origin), let dimensions = AXValueCreate(.cgSize, &size) {
            element.set(kAXPositionAttribute, position)
            element.set(kAXSizeAttribute, dimensions)
            element.set(kAXPositionAttribute, position)
        }
        if enhanced { appElement.set("AXEnhancedUserInterface", kCFBooleanTrue) }
    }
}

struct ScreenWindow {
    let id: CGWindowID
    let pid: pid_t
    let frame: CGRect
}

enum WindowServer {
    /// Normal-layer windows of other apps currently on screen, front to back.
    static func visibleWindows() -> [ScreenWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 80, bounds.height >= 60 else { return nil }
            return ScreenWindow(id: number, pid: pid, frame: bounds)
        }
    }

    static func topWindow(at point: CGPoint) -> ScreenWindow? {
        visibleWindows().first { $0.frame.contains(point) }
    }
}

struct Display {
    /// Whole display, AX coordinates.
    let frame: CGRect
    /// Usable area minus menu bar and Dock, AX coordinates.
    let workArea: CGRect
}

enum ScreenGeometry {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// AppKit uses a bottom-left origin on the primary screen; AX uses top-left.
    /// The flip is its own inverse, so this converts both ways.
    static func toAX(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func toAppKit(_ rect: CGRect) -> CGRect { toAX(rect) }

    static func toAX(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    static func currentDisplays() -> [Display] {
        let menuBars = menuBarFrames()
        return NSScreen.screens.map { screen in
            let frame = toAX(screen.frame)
            var work = toAX(screen.visibleFrame)
            // visibleFrame can omit the menu bar on secondary displays, so
            // trim whatever menu bar the window server actually draws there.
            for bar in menuBars where bar.intersects(work) && abs(bar.minY - frame.minY) < 2 {
                let top = max(work.minY, bar.maxY)
                work = CGRect(x: work.minX, y: top, width: work.width, height: work.maxY - top)
            }
            return Display(frame: frame, workArea: work)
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
}
