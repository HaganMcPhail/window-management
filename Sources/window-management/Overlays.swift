import AppKit

@MainActor
final class OverlayPanel: NSPanel {
    /// `allSpaces` is for transient overlays; tab bars stay on their group's Space.
    init(content: NSView, level: NSWindow.Level, clickThrough: Bool, allSpaces: Bool = false) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        self.level = level
        collectionBehavior = allSpaces ? [.canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary] : [.ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = clickThrough
        contentView = content
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// `rect` is in Accessibility (top-left origin) coordinates.
    func show(at rect: CGRect) {
        setFrame(ScreenGeometry.toAppKit(rect), display: true)
        orderFrontRegardless()
    }

    func move(to rect: CGRect) {
        setFrame(ScreenGeometry.toAppKit(rect), display: true)
    }

    /// Top-left of the panel in AX coordinates.
    var axFrame: CGRect { ScreenGeometry.toAX(frame) }
}

struct TabModel: Equatable {
    let window: CGWindowID
    let title: String
    let icon: NSImage?
    let isActive: Bool
}

@MainActor
final class TabBarView: NSView {
    var tabs: [TabModel] = [] { didSet { needsDisplay = true } }
    var onSelect: ((CGWindowID) -> Void)?
    var onPullOut: ((CGWindowID) -> Void)?
    /// Cursor position (AX coordinates) while the whole bar is dragged.
    var onDragMoved: ((CGPoint) -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?

    private let ejectWidth: CGFloat = 20
    private var pressLocation: CGPoint?
    private var pressPoint: CGPoint = .zero
    private var panelOriginAtPress: CGPoint = .zero
    private var dragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func tabRect(_ index: Int) -> CGRect {
        let width = bounds.width / CGFloat(max(tabs.count, 1))
        return CGRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height).insetBy(dx: 2, dy: 3)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        for (index, tab) in tabs.enumerated() {
            let rect = tabRect(index)
            if tab.isActive {
                NSColor.controlAccentColor.withAlphaComponent(0.28).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
            } else if index > 0, !tabs[index - 1].isActive {
                NSColor.separatorColor.setFill()
                CGRect(x: rect.minX - 2, y: rect.minY + 4, width: 1, height: rect.height - 8).fill()
            }
            var x = rect.minX + 8
            if let icon = tab.icon {
                icon.draw(in: CGRect(x: x, y: rect.midY - 8, width: 16, height: 16))
                x += 21
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: tab.isActive ? .semibold : .regular),
                .foregroundColor: tab.isActive ? NSColor.labelColor : NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
            let titleRect = CGRect(x: x, y: rect.midY - 8, width: max(0, rect.maxX - ejectWidth - x - 2), height: 16)
            (tab.title as NSString).draw(in: titleRect, withAttributes: attributes)
            let eject: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.tertiaryLabelColor,
            ]
            ("⏏" as NSString).draw(at: CGPoint(x: rect.maxX - ejectWidth + 3, y: rect.midY - 8), withAttributes: eject)
        }
    }

    override func mouseDown(with event: NSEvent) {
        pressLocation = NSEvent.mouseLocation
        pressPoint = convert(event.locationInWindow, from: nil)
        panelOriginAtPress = window?.frame.origin ?? .zero
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressLocation else { return }
        let now = NSEvent.mouseLocation
        if !dragging, hypot(now.x - pressLocation.x, now.y - pressLocation.y) > 4 {
            dragging = true
        }
        guard dragging else { return }
        window?.setFrameOrigin(CGPoint(
            x: panelOriginAtPress.x + now.x - pressLocation.x,
            y: panelOriginAtPress.y + now.y - pressLocation.y
        ))
        onDragMoved?(ScreenGeometry.toAX(now))
    }

    override func mouseUp(with event: NSEvent) {
        guard pressLocation != nil else { return }
        pressLocation = nil
        if dragging {
            dragging = false
            onDragEnded?(ScreenGeometry.toAX(NSEvent.mouseLocation))
            return
        }
        guard let index = tabs.indices.first(where: { tabRect($0).contains(pressPoint) }) else { return }
        if pressPoint.x >= tabRect(index).maxX - ejectWidth {
            onPullOut?(tabs[index].window)
        } else {
            onSelect?(tabs[index].window)
        }
    }
}

/// Outline used while choosing windows to tab together.
@MainActor
final class HighlightView: NSView {
    enum Style { case source, target }

    var style: Style = .target { didSet { needsDisplay = true } }
    var label: String = "" { didSet { needsDisplay = true } }
    var hint: String = "" { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 3), xRadius: 12, yRadius: 12)
        path.lineWidth = 5
        switch style {
        case .source:
            NSColor.systemOrange.withAlphaComponent(0.9).setStroke()
            path.setLineDash([14, 8], count: 2, phase: 0)
            path.stroke()
        case .target:
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.stroke()
        }
        guard !label.isEmpty else { return }

        let title: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let detail: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.85),
        ]
        let titleSize = (label as NSString).size(withAttributes: title)
        let hintSize = hint.isEmpty ? .zero : (hint as NSString).size(withAttributes: detail)
        let width = min(max(titleSize.width, hintSize.width) + 32, bounds.width - 16)
        let height = titleSize.height + (hint.isEmpty ? 0 : hintSize.height + 4) + 20
        let box = CGRect(x: bounds.midX - width / 2, y: style == .target ? bounds.midY - height / 2 : bounds.maxY - height - 14, width: width, height: height)
        let fill = style == .target ? NSColor.controlAccentColor : NSColor.systemOrange
        fill.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        var titleAttributes = title
        titleAttributes[.paragraphStyle] = paragraph
        var detailAttributes = detail
        detailAttributes[.paragraphStyle] = paragraph
        (label as NSString).draw(in: CGRect(x: box.minX + 8, y: box.maxY - 10 - titleSize.height, width: box.width - 16, height: titleSize.height), withAttributes: titleAttributes)
        if !hint.isEmpty {
            (hint as NSString).draw(in: CGRect(x: box.minX + 8, y: box.minY + 10, width: box.width - 16, height: hintSize.height), withAttributes: detailAttributes)
        }
    }
}

struct PickerRow {
    let icon: NSImage?
    let appName: String
    let title: String
    let tabCount: Int
}

/// The ⌃⌥T switcher: one row per window or group, like ⌘Tab but as a list.
@MainActor
final class PickerListView: NSView {
    static let width: CGFloat = 480
    static let rowHeight: CGFloat = 44
    static let headerHeight: CGFloat = 34
    static let footerHeight: CGFloat = 30
    static let maxVisibleRows = 10

    var rows: [PickerRow] = [] { didSet { needsDisplay = true } }
    var selected = 0 { didSet { needsDisplay = true } }
    var onPick: ((Int) -> Void)?
    private var firstVisible = 0

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static func height(for count: Int) -> CGFloat {
        headerHeight + CGFloat(min(count, maxVisibleRows)) * rowHeight + footerHeight
    }

    private func rowRect(_ index: Int) -> CGRect {
        CGRect(x: 8, y: Self.headerHeight + CGFloat(index - firstVisible) * Self.rowHeight, width: bounds.width - 16, height: Self.rowHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        if selected < firstVisible { firstVisible = selected }
        if selected >= firstVisible + Self.maxVisibleRows { firstVisible = selected - Self.maxVisibleRows + 1 }

        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        NSColor.separatorColor.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14).stroke()

        let header: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        ("Add as a tab" as NSString).draw(at: CGPoint(x: 18, y: 11), withAttributes: header)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let visible = firstVisible..<min(rows.count, firstVisible + Self.maxVisibleRows)
        for index in visible {
            let row = rows[index]
            let rect = rowRect(index)
            let isSelected = index == selected
            if isSelected {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
            }
            row.icon?.draw(in: CGRect(x: rect.minX + 10, y: rect.midY - 14, width: 28, height: 28), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            var right = rect.maxX - 12
            if row.tabCount > 1 {
                let badge = "\(row.tabCount) tabs" as NSString
                let badgeAttributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: isSelected ? NSColor.white.withAlphaComponent(0.85) : NSColor.secondaryLabelColor,
                ]
                let size = badge.size(withAttributes: badgeAttributes)
                right -= size.width
                badge.draw(at: CGPoint(x: right, y: rect.midY - size.height / 2), withAttributes: badgeAttributes)
                right -= 10
            }
            let textX = rect.minX + 48
            let showTitle = !row.title.isEmpty && row.title != row.appName
            let nameAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: isSelected ? NSColor.white : NSColor.labelColor,
                .paragraphStyle: paragraph,
            ]
            let nameY = showTitle ? rect.minY + 6 : rect.midY - 8
            (row.appName as NSString).draw(in: CGRect(x: textX, y: nameY, width: right - textX, height: 17), withAttributes: nameAttributes)
            if showTitle {
                let titleAttributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 12),
                    .foregroundColor: isSelected ? NSColor.white.withAlphaComponent(0.85) : NSColor.secondaryLabelColor,
                    .paragraphStyle: paragraph,
                ]
                (row.title as NSString).draw(in: CGRect(x: textX, y: rect.minY + 23, width: right - textX, height: 16), withAttributes: titleAttributes)
            }
        }

        let hint: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let more = rows.count > Self.maxVisibleRows ? "  ·  \(rows.count) windows" : ""
        ("↑↓ choose  ·  Return add  ·  Esc cancel\(more)" as NSString)
            .draw(at: CGPoint(x: 18, y: bounds.maxY - Self.footerHeight + 8), withAttributes: hint)
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let visible = firstVisible..<min(rows.count, firstVisible + Self.maxVisibleRows)
        if let index = visible.first(where: { rowRect($0).contains(point) }) {
            onPick?(index)
        }
    }
}

@MainActor
final class PickerList {
    private let view = PickerListView()
    private lazy var panel: OverlayPanel = {
        let panel = OverlayPanel(content: view, level: .popUpMenu, clickThrough: false, allSpaces: true)
        panel.hasShadow = true
        return panel
    }()

    var onPick: ((Int) -> Void)? {
        get { view.onPick }
        set { view.onPick = newValue }
    }

    /// Centres the list in `area` (AX coordinates).
    func show(rows: [PickerRow], in area: CGRect) {
        view.rows = rows
        view.selected = 0
        let size = CGSize(width: PickerListView.width, height: PickerListView.height(for: rows.count))
        panel.show(at: CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height).integral)
    }

    func select(_ index: Int) {
        view.selected = index
    }

    func hide() {
        panel.orderOut(nil)
    }
}

@MainActor
final class Highlight {
    private let view = HighlightView()
    private lazy var panel = OverlayPanel(content: view, level: .floating, clickThrough: true, allSpaces: true)

    func show(_ rect: CGRect, style: HighlightView.Style, label: String = "", hint: String = "") {
        view.style = style
        view.label = label
        view.hint = hint
        panel.show(at: rect.insetBy(dx: -4, dy: -4))
    }

    func hide() {
        panel.orderOut(nil)
    }
}
