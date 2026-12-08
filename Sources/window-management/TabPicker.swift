import AppKit
import Carbon.HIToolbox
import WindowManagementCore

/// ⌃⌥T: lists the other windows so one can be added as a tab of the focused
/// window (or its group). Arrows choose, Return adds, Escape cancels.
@MainActor
final class TabPicker {
    private struct Choice {
        let window: CGWindowID
        let pid: pid_t
        let frame: CGRect
        /// Set when the choice is another group; the whole group comes along.
        let groupID: Int?
        let row: PickerRow
    }

    private let groups: GroupManager
    private let hotKeys: HotKeys
    private let sourceHighlight = Highlight()
    private let targetHighlight = Highlight()
    private let list = PickerList()

    private var source: AXWindow?
    private var choices: [Choice] = []
    private var selection = 0
    private var tokens: [UInt32] = []
    private var timeout: DispatchWorkItem?

    private(set) var isActive = false

    init(groups: GroupManager, hotKeys: HotKeys) {
        self.groups = groups
        self.hotKeys = hotKeys
        list.onPick = { [weak self] index in
            self?.selection = index
            self?.confirm()
        }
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
        choices = makeChoices(excluding: Set(groups.model.group(containing: source.id)?.windows ?? [source.id]))
        guard !choices.isEmpty else {
            NSSound.beep()
            return
        }
        self.source = source
        selection = 0
        isActive = true
        sourceHighlight.show(sourceFrame, style: .source, label: "Add a tab to \(source.appName)")
        let displays = ScreenGeometry.currentDisplays()
        let area = Displays.bestScreen(for: sourceFrame, among: displays.map(\.frame)).map { displays[$0].workArea } ?? sourceFrame
        list.show(rows: choices.map(\.row), in: area)
        showSelection()
        captureKeys()
        let work = DispatchWorkItem { [weak self] in self?.cancel() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    func move(_ direction: PickDirection) {
        guard isActive else { return }
        let offset = direction == .up || direction == .left ? -1 : 1
        selection = WindowPicker.step(from: selection, by: offset, count: choices.count)
        showSelection()
    }

    func confirm() {
        guard isActive, let source, choices.indices.contains(selection) else {
            cancel()
            return
        }
        let choice = choices[selection]
        finish()
        if let groupID = choice.groupID {
            groups.merge(groupID, with: source)
        } else if let target = AXWindow.find(choice.window, pid: choice.pid) {
            groups.join(target, with: source)
        } else {
            NSSound.beep()
        }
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
        list.hide()
        source = nil
    }

    /// Other windows front to back, one entry per group.
    private func makeChoices(excluding sourceGroup: Set<CGWindowID>) -> [Choice] {
        let visible = WindowServer.visibleWindows()
        let pids = Dictionary(visible.map { ($0.id, $0.pid) }, uniquingKeysWith: { first, _ in first })
        var seenGroups = Set<Int>()
        var result: [Choice] = []
        for window in visible where !sourceGroup.contains(window.id) {
            let group = groups.model.group(containing: window.id)
            if let group, !seenGroups.insert(group.id).inserted { continue }
            let id = group?.active ?? window.id
            let pid = pids[id] ?? window.pid
            guard let ax = AXWindow.find(id, pid: pid), group != nil || ax.isStandard else { continue }
            let app = NSRunningApplication(processIdentifier: pid)
            let row = PickerRow(
                icon: app?.icon,
                appName: app?.localizedName ?? "Window",
                title: ax.title,
                tabCount: group?.windows.count ?? 1
            )
            result.append(Choice(window: id, pid: pid, frame: group?.frame ?? window.frame, groupID: group?.id, row: row))
        }
        return result
    }

    private func showSelection() {
        guard choices.indices.contains(selection) else { return }
        targetHighlight.show(choices[selection].frame, style: .target)
        list.select(selection)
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
