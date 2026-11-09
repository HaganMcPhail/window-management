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
        var id: CGWindowID = 0
        guard _AXUIElementGetWindow(element, &id) == .success else { return nil }
        return AXWindow(element: element, id: id, pid: pid)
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

struct Display {
    /// Whole display, AX coordinates.
    let frame: CGRect
    /// Usable area minus menu bar and Dock, AX coordinates.
    let workArea: CGRect
}

enum ScreenGeometry {
    /// AppKit uses a bottom-left origin on the primary screen; AX uses top-left.
    private static func toAX(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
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
