import AppKit
import ApplicationServices

private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [.control, .option], enabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller = Controller()
    private var statusItem: NSStatusItem?
    private var permissionTimer: Timer?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "square.split.2x2", accessibilityDescription: "mwmtwisb")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        controller.onChange = { [weak self] in self?.updateStatusTitle() }

        installSignalHandlers()

        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(prompt) {
            controller.start()
        } else {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard AXIsProcessTrusted() else { return }
                    timer.invalidate()
                    self?.controller.start()
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.restoreAll()
    }

    private func installSignalHandlers() {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.controller.restoreAll() }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func updateStatusTitle() {
        guard let (display, space) = controller.statusContext() else { return }
        let depth = space.camera.depth
        statusItem?.button?.title = depth > 0 ? " \(depth)" : ""
        statusItem?.button?.toolTip = "\(display.name): \(controller.describe(space.camera))"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let c = controller

        guard c.isRunning, let (display, ws) = c.menuContext() else {
            menu.addItem(ActionItem("Grant Accessibility Access…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            })
            menu.addItem(.separator())
            menu.addItem(ActionItem("Quit mwmtwisb", key: "q", modifiers: .command) { NSApp.terminate(nil) })
            return
        }

        let id = display.id
        let header = NSMenuItem(title: "\(display.name): \(c.describe(ws.camera))", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if !c.tapActive {
            let warning = NSMenuItem(title: "Mouse tap unavailable: drag-to-dock is off", action: nil, keyEquivalent: "")
            warning.isEnabled = false
            menu.addItem(warning)
        }
        menu.addItem(.separator())

        menu.addItem(ActionItem("Back", key: String(UnicodeScalar(NSLeftArrowFunctionKey)!), enabled: ws.canGoBack) { c.back(id) })
        menu.addItem(ActionItem("Forward", key: String(UnicodeScalar(NSRightArrowFunctionKey)!), enabled: ws.canGoForward) { c.forward(id) })
        menu.addItem(ActionItem("Zoom Out", key: String(UnicodeScalar(NSUpArrowFunctionKey)!), enabled: ws.camera.parent != nil) { c.zoomOut(id) })
        menu.addItem(ActionItem("Zoom In", key: String(UnicodeScalar(NSDownArrowFunctionKey)!), enabled: !ws.camera.isLeaf) { c.zoomIn(id) })
        menu.addItem(ActionItem("Overview", key: "o", enabled: ws.camera !== ws.root) { c.overview(id) })
        menu.addItem(ActionItem("Desktop", key: "d") { c.toggleDesktop(id) })
        menu.addItem(.separator())

        let framesHeader = NSMenuItem(title: "Saved Frames", action: nil, keyEquivalent: "")
        framesHeader.isEnabled = false
        menu.addItem(framesHeader)
        for (index, frame) in ws.savedFrames.enumerated() {
            let key = index < 9 ? "\(index + 1)" : ""
            let item = ActionItem(frame.name, key: key) { c.goToFrame(id: frame.id, on: id) }
            item.state = frame.nodeID == ws.camera.id ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(ActionItem("Save Current Frame", key: "s") { c.saveFrame(id) })
        if !ws.savedFrames.isEmpty {
            let remove = NSMenuItem(title: "Remove Saved Frame", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for frame in ws.savedFrames {
                submenu.addItem(ActionItem(frame.name) { c.removeFrame(id: frame.id, on: id) })
            }
            remove.submenu = submenu
            menu.addItem(remove)
        }
        menu.addItem(.separator())

        menu.addItem(ActionItem("Focus / Unfocus Current Window", key: "f") { c.toggleFocusOfFocusedWindow() })
        menu.addItem(ActionItem("Rotate Split", key: "r") { c.rotateFocusedSplit() })
        menu.addItem(ActionItem("Pull Current Window Out", key: "u") { c.pullOutFocusedWindow() })
        menu.addItem(.separator())

        let pinch = ActionItem("Pinch to Zoom Anywhere") { c.pinchAnywhere.toggle() }
        pinch.state = c.pinchAnywhere ? .on : .off
        pinch.toolTip = "When off, pinching only navigates over the desktop, icons, and tab bars."
        menu.addItem(pinch)
        menu.addItem(ActionItem("Re-scan Windows") { c.rescan() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Quit mwmtwisb (restores windows)", key: "q", modifiers: .command) { NSApp.terminate(nil) })
    }
}
