import AppKit
import Carbon.HIToolbox
import MWMCore

/// Moves the focused window in response to the global shortcuts.
@MainActor
final class Snapper {
    private let hotKeys = HotKeys()
    /// What the last press did to each window, so a second press can step on.
    private var last: [CGWindowID: (position: SnapPosition, frame: CGRect)] = [:]

    func registerHotKeys() {
        let snap = UInt32(controlKey | optionKey)
        let move = UInt32(controlKey | optionKey | cmdKey)
        hotKeys.register(kVK_LeftArrow, modifiers: snap) { [weak self] in self?.snap(.left) }
        hotKeys.register(kVK_RightArrow, modifiers: snap) { [weak self] in self?.snap(.right) }
        hotKeys.register(kVK_UpArrow, modifiers: snap) { [weak self] in self?.snap(.top) }
        hotKeys.register(kVK_DownArrow, modifiers: snap) { [weak self] in self?.snap(.bottom) }
        hotKeys.register(kVK_ANSI_F, modifiers: snap) { [weak self] in self?.snap(.fill) }
        hotKeys.register(kVK_LeftArrow, modifiers: move) { [weak self] in self?.moveToDisplay(.left) }
        hotKeys.register(kVK_RightArrow, modifiers: move) { [weak self] in self?.moveToDisplay(.right) }
    }

    /// Shortcuts another app (often Rectangle) already owns.
    var failedHotKeys: Int { hotKeys.failures }

    func snap(_ command: SnapCommand) {
        guard let (window, frame, display, _) = target() else { return }
        let previous = last[window.id]
        let position = Snap.position(
            for: command, current: frame, in: display.workArea,
            previous: previous?.position, previousFrame: previous?.frame
        )
        let rect = position.rect(in: display.workArea)
        window.setFrame(rect)
        last[window.id] = (position, window.frame ?? rect)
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
        window.setFrame(rect)
        if let previous = last[window.id], Snap.approximatelyEqual(frame, previous.frame) {
            last[window.id] = (previous.position, window.frame ?? rect)
        }
    }

    private func target() -> (AXWindow, CGRect, Display, [Display])? {
        guard AXIsProcessTrusted() else {
            promptForAccessibility()
            return nil
        }
        let displays = ScreenGeometry.currentDisplays()
        guard let window = AXWindow.focused(), let frame = window.frame,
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
