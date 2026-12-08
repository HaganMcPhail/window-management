import AppKit
import ApplicationServices
import WindowManagementCore

private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [.control, .option], handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let snapper = Snapper()
    private lazy var dragWatcher = DragWatcher(groups: snapper.groups)
    private var statusItem: NSStatusItem?
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "window-management")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        snapper.registerHotKeys()
        if AXIsProcessTrusted() {
            dragWatcher.start()
        } else {
            promptForAccessibility()
            // The drag watcher's event tap needs the permission to exist first.
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard AXIsProcessTrusted() else { return }
                    timer.invalidate()
                    self?.dragWatcher.start()
                }
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = snapper
        let arrow = { (key: Int) in String(UnicodeScalar(UInt16(key))!) }

        if !AXIsProcessTrusted() {
            menu.addItem(ActionItem("Grant Accessibility Access…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            })
            menu.addItem(.separator())
        }
        if s.failedHotKeys > 0 {
            let warning = NSMenuItem(title: "\(s.failedHotKeys) shortcut(s) taken by another app; quit it and relaunch", action: nil, keyEquivalent: "")
            warning.isEnabled = false
            menu.addItem(warning)
            menu.addItem(.separator())
        }

        // Menu clicks act on the window that was focused before the menu opened.
        menu.addItem(ActionItem("Left Half (again: ⅓, then ⅔)", key: arrow(NSLeftArrowFunctionKey)) { s.snap(.left) })
        menu.addItem(ActionItem("Right Half (again: ⅓, then ⅔)", key: arrow(NSRightArrowFunctionKey)) { s.snap(.right) })
        menu.addItem(ActionItem("Top Half", key: arrow(NSUpArrowFunctionKey)) { s.snap(.top) })
        menu.addItem(ActionItem("Bottom Half", key: arrow(NSDownArrowFunctionKey)) { s.snap(.bottom) })
        menu.addItem(ActionItem("Fill Screen", key: "f") { s.snap(.fill) })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Move to Monitor on Left", key: arrow(NSLeftArrowFunctionKey), modifiers: [.control, .option, .command]) {
            s.moveToDisplay(.left)
        })
        menu.addItem(ActionItem("Move to Monitor on Right", key: arrow(NSRightArrowFunctionKey), modifiers: [.control, .option, .command]) {
            s.moveToDisplay(.right)
        })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Tab With…", key: "t") { s.picker.begin() })
        menu.addItem(ActionItem("Pull Out of Tab Group", key: "t", modifiers: [.control, .option, .shift]) { s.pullOutFocused() })
        menu.addItem(ActionItem("Previous Tab", key: "[") { s.groups.cycleFocusedGroup(by: -1) })
        menu.addItem(ActionItem("Next Tab", key: "]") { s.groups.cycleFocusedGroup(by: 1) })
        menu.addItem(ActionItem("Next Tab", key: " ", modifiers: [.control, .option]) { s.groups.cycleFocusedGroup(by: 1) })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Quit window-management", key: "q", modifiers: .command) { NSApp.terminate(nil) })
    }
}
