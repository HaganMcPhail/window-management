import AppKit
import Carbon.HIToolbox
import MWMCore

/// ⌃⌥T: outlines the focused window, then arrow keys pick which window to
/// tab it with. Return confirms, Escape cancels.
@MainActor
final class TabPicker {
    private let groups: GroupManager
    private let hotKeys: HotKeys
    private let sourceHighlight = Highlight()
    private let targetHighlight = Highlight()

    private var source: AXWindow?
    private var candidates: [PickCandidate] = []
    private var owners: [CGWindowID: pid_t] = [:]
    private var selection: CGWindowID?
    private var tokens: [UInt32] = []
    private var timeout: DispatchWorkItem?

    private(set) var isActive = false

    init(groups: GroupManager, hotKeys: HotKeys) {
        self.groups = groups
        self.hotKeys = hotKeys
    }

    func begin() {
        if isActive {
            confirm()
            return
        }
        guard AXIsProcessTrusted() else {
            promptForAccessibility()
            return
        }
        guard let source = AXWindow.focused(), let sourceFrame = frame(of: source) else {
            NSSound.beep()
            return
        }
        let sourceGroup = Set(groups.model.group(containing: source.id)?.windows ?? [source.id])
        var seenGroups = Set<Int>()
        candidates = []
        owners = [:]
        let visible = WindowServer.visibleWindows()
        let pids = Dictionary(visible.map { ($0.id, $0.pid) }, uniquingKeysWith: { first, _ in first })
        for window in visible where !sourceGroup.contains(window.id) {
            if let group = groups.model.group(containing: window.id) {
                guard seenGroups.insert(group.id).inserted else { continue }
                candidates.append(PickCandidate(window: group.active, frame: group.frame))
                owners[group.active] = pids[group.active] ?? window.pid
            } else {
                candidates.append(PickCandidate(window: window.id, frame: window.frame))
                owners[window.id] = window.pid
            }
        }
        guard let first = WindowPicker.initial(for: sourceFrame, candidates: candidates) else {
            NSSound.beep()
            return
        }
        self.source = source
        selection = first
        isActive = true
        sourceHighlight.show(sourceFrame, style: .source, label: "Tabbing \(source.appName)")
        showSelection()
        captureKeys()
        let work = DispatchWorkItem { [weak self] in self?.cancel() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    func move(_ direction: PickDirection) {
        guard isActive, let current = candidates.first(where: { $0.window == selection }) else { return }
        if let next = WindowPicker.step(from: current.frame, toward: direction, candidates: candidates.filter { $0.window != current.window }) {
            selection = next
            showSelection()
        } else {
            NSSound.beep()
        }
    }

    func confirm() {
        guard isActive, let source, let selection, let pid = owners[selection],
              let target = AXWindow.find(selection, pid: pid) else {
            cancel()
            return
        }
        finish()
        groups.join(source, with: target)
    }

    func cancel() {
        finish()
    }

    private func finish() {
        isActive = false
        timeout?.cancel()
        tokens.forEach(hotKeys.unregister)
        tokens = []
        sourceHighlight.hide()
        targetHighlight.hide()
        source = nil
    }

    private func showSelection() {
        guard let candidate = candidates.first(where: { $0.window == selection }) else { return }
        let name = owners[candidate.window].flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "window"
        targetHighlight.show(
            candidate.frame,
            style: .target,
            label: "Tab with \(name)",
            hint: "Arrow keys to choose · Return to tab · Esc to cancel"
        )
    }

    /// Plain arrows, Return and Escape belong to the picker only while it is open.
    private func captureKeys() {
        let keys: [(Int, () -> Void)] = [
            (kVK_LeftArrow, { [weak self] in self?.move(.left) }),
            (kVK_RightArrow, { [weak self] in self?.move(.right) }),
            (kVK_UpArrow, { [weak self] in self?.move(.up) }),
            (kVK_DownArrow, { [weak self] in self?.move(.down) }),
            (kVK_Return, { [weak self] in self?.confirm() }),
            (kVK_ANSI_KeypadEnter, { [weak self] in self?.confirm() }),
            (kVK_Escape, { [weak self] in self?.cancel() }),
        ]
        for (key, action) in keys {
            if let token = hotKeys.register(key, modifiers: 0, countFailure: false, action: action) {
                tokens.append(token)
            }
        }
    }

    private func frame(of window: AXWindow) -> CGRect? {
        groups.model.group(containing: window.id)?.frame ?? window.frame
    }
}
