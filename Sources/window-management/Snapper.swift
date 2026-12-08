import AppKit
import Carbon.HIToolbox
import WindowManagementCore

/// Moves the focused window (or its whole tab group) for the global shortcuts.
@MainActor
final class Snapper {
    let hotKeys = HotKeys()
    let groups = GroupManager()
    private(set) lazy var picker = TabPicker(groups: groups, hotKeys: hotKeys)
    /// What the last press did to each window, so a second press can step on.
    private var last: [CGWindowID: (position: SnapPosition, frame: CGRect)] = [:]

    func registerHotKeys() {
        let snap = UInt32(controlKey | optionKey)
        let move = UInt32(controlKey | optionKey | cmdKey)
        let shifted = UInt32(controlKey | optionKey | shiftKey)
        hotKeys.register(kVK_LeftArrow, modifiers: snap) { [weak self] in self?.arrow(.left) }
        hotKeys.register(kVK_RightArrow, modifiers: snap) { [weak self] in self?.arrow(.right) }
        hotKeys.register(kVK_UpArrow, modifiers: snap) { [weak self] in self?.arrow(.up) }
        hotKeys.register(kVK_DownArrow, modifiers: snap) { [weak self] in self?.arrow(.down) }
        hotKeys.register(kVK_ANSI_F, modifiers: snap) { [weak self] in self?.snap(.fill) }
        hotKeys.register(kVK_LeftArrow, modifiers: move) { [weak self] in self?.moveToDisplay(.left) }
        hotKeys.register(kVK_RightArrow, modifiers: move) { [weak self] in self?.moveToDisplay(.right) }
        hotKeys.register(kVK_ANSI_T, modifiers: snap) { [weak self] in self?.picker.begin() }
        hotKeys.register(kVK_ANSI_T, modifiers: shifted) { [weak self] in self?.pullOutFocused() }
        hotKeys.register(kVK_ANSI_LeftBracket, modifiers: snap) { [weak self] in self?.groups.cycleFocusedGroup(by: -1) }
        hotKeys.register(kVK_ANSI_RightBracket, modifiers: snap) { [weak self] in self?.groups.cycleFocusedGroup(by: 1) }
        hotKeys.register(kVK_Space, modifiers: snap) { [weak self] in self?.groups.cycleFocusedGroup(by: 1) }
    }

    /// Shortcuts another app (often Rectangle) already owns.
    var failedHotKeys: Int { hotKeys.failures }

    /// ⌃⌥ + arrow snaps, unless the tab picker is open (people keep holding ⌃⌥).
    private func arrow(_ direction: PickDirection) {
        if picker.isActive {
            picker.move(direction)
            return
        }
        switch direction {
        case .left: snap(.left)
        case .right: snap(.right)
        case .up: snap(.top)
        case .down: snap(.bottom)
        }
    }

    func snap(_ command: SnapCommand) {
        guard let (window, frame, display, _) = target() else { return }
        let previous = last[window.id]
        let position = Snap.position(
            for: command, current: frame, in: display.workArea,
            previous: previous?.position, previousFrame: previous?.frame
        )
        let rect = position.rect(in: display.workArea)
        let landed = place(window, in: rect)
        last[window.id] = (position, landed)
    }

    func moveToDisplay(_ direction: Direction) {
        guard let (window, frame, display, displays) = target() else { return }
        let frames = displays.map(\.frame)
        guard let from = frames.firstIndex(of: display.frame),
              let to = Displays.neighbor(of: from, toThe: direction, among: frames) else {
            NSSound.beep()
            return
        }
        let rect = Displays.transfer(frame, from: display.workArea, to: displays[to].workArea)
        let landed = place(window, in: rect)
        if let previous = last[window.id], Snap.approximatelyEqual(frame, previous.frame) {
            last[window.id] = (previous.position, landed)
        }
    }

    func pullOutFocused() {
        guard let window = AXWindow.focused(), groups.isGrouped(window.id) else {
            NSSound.beep()
            return
        }
        groups.pullOut(window.id, nudge: true)
    }

    /// Grouped windows move as a group: `rect` is the group's outer frame.
    private func place(_ window: AXWindow, in rect: CGRect) -> CGRect {
        if groups.isGrouped(window.id) {
            groups.setFrame(rect, ofGroupContaining: window.id)
            return rect.integral
        }
        window.setFrame(rect)
        return window.frame ?? rect
    }

    /// The focused window, the frame it (or its group) occupies, and its display.
    private func target() -> (AXWindow, CGRect, Display, [Display])? {
        guard AXIsProcessTrusted() else {
            promptForAccessibility()
            return nil
        }
        let displays = ScreenGeometry.currentDisplays()
        guard let window = AXWindow.focused(),
              let frame = groups.model.group(containing: window.id)?.frame ?? window.frame,
              let index = Displays.bestScreen(for: frame, among: displays.map(\.frame)) else {
            NSSound.beep()
            return nil
        }
        return (window, frame, displays[index], displays)
    }
}

func promptForAccessibility() {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
}
