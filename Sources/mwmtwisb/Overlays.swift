import AppKit

@MainActor
final class OverlayPanel: NSPanel {
    init(content: NSView, clickThrough: Bool = false) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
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
    var onDoubleClick: (() -> Void)?
    /// Cursor positions in AX coordinates while the whole bar is dragged.
    var onDragMoved: ((CGPoint) -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?

    private let closeWidth: CGFloat = 18
    private var pressLocation: CGPoint?
    private var pressPoint: CGPoint = .zero
    private var panelOriginAtPress: CGPoint = .zero
    private var dragging = false

    private static func axPoint(_ screenPoint: CGPoint) -> CGPoint {
        CGPoint(x: screenPoint.x, y: ScreenGeometry.primaryHeight - screenPoint.y)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func tabRect(_ index: Int) -> CGRect {
        let width = bounds.width / CGFloat(max(tabs.count, 1))
        return CGRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height).insetBy(dx: 2, dy: 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        for (index, tab) in tabs.enumerated() {
            let rect = tabRect(index)
            if tab.isActive {
                NSColor.controlAccentColor.withAlphaComponent(0.3).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
            }
            var x = rect.minX + 6
            if let icon = tab.icon {
                icon.draw(in: CGRect(x: x, y: rect.midY - 8, width: 16, height: 16))
                x += 20
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: tab.isActive ? .semibold : .regular),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph,
            ]
            let titleRect = CGRect(x: x, y: rect.midY - 8, width: max(0, rect.maxX - closeWidth - x - 4), height: 16)
            (tab.title as NSString).draw(in: titleRect, withAttributes: attributes)
            let close: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
            ("⏏" as NSString).draw(at: CGPoint(x: rect.maxX - closeWidth, y: rect.midY - 8), withAttributes: close)
        }
    }

    override func mouseDown(with event: NSEvent) {
        pressLocation = nil
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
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
        onDragMoved?(Self.axPoint(now))
    }

    override func mouseUp(with event: NSEvent) {
        guard pressLocation != nil else { return }
        pressLocation = nil
        if dragging {
            dragging = false
            onDragEnded?(Self.axPoint(NSEvent.mouseLocation))
            return
        }
        guard let index = tabs.indices.first(where: { tabRect($0).contains(pressPoint) }) else { return }
        let tab = tabs[index]
        if pressPoint.x >= tabRect(index).maxX - closeWidth {
            onPullOut?(tab.window)
        } else {
            onSelect?(tab.window)
        }
    }
}

/// A tile on a particular display; node IDs are only unique per display.
struct TileKey: Hashable {
    let display: CGDirectDisplayID
    let node: Int
}

struct IconModel: Equatable {
    let key: TileKey
    let rect: CGRect
    let icon: NSImage?
    let label: String
    let count: Int
}

/// Stands in for a tile too small to show its window.
@MainActor
final class IconTileView: NSView {
    var model: IconModel? { didSet { needsDisplay = true } }
    var onClick: ((TileKey) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let model else { return }
        let background = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        NSColor.windowBackgroundColor.withAlphaComponent(0.55).setFill()
        background.fill()
        NSColor.separatorColor.setStroke()
        background.lineWidth = 1
        background.stroke()

        let showLabel = bounds.height >= 70 && bounds.width >= 70
        let side = max(8, min(min(bounds.width, bounds.height) * 0.55, 96))
        let iconRect = CGRect(
            x: bounds.midX - side / 2,
            y: bounds.midY - side / 2 + (showLabel ? 8 : 0),
            width: side,
            height: side
        )
        model.icon?.draw(in: iconRect)

        if model.count > 1, side >= 24 {
            let badge = "\(model.count)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .bold),
                .foregroundColor: NSColor.white,
            ]
            let size = badge.size(withAttributes: attributes)
            let badgeRect = CGRect(x: iconRect.maxX - size.width - 4, y: iconRect.maxY - size.height - 2, width: size.width + 8, height: size.height + 2)
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: badgeRect.height / 2, yRadius: badgeRect.height / 2).fill()
            badge.draw(at: CGPoint(x: badgeRect.minX + 4, y: badgeRect.minY + 1), withAttributes: attributes)
        }

        if showLabel {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph,
            ]
            (model.label as NSString).draw(in: CGRect(x: 4, y: iconRect.minY - 18, width: bounds.width - 8, height: 14), withAttributes: attributes)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let model { onClick?(model.key) }
    }
}

@MainActor
final class PreviewView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 10, yRadius: 10)
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
        path.lineWidth = 3
        path.stroke()
    }
}

@MainActor
final class OverlayManager {
    var onSelectTab: ((CGWindowID) -> Void)?
    var onPullOut: ((CGWindowID) -> Void)?
    var onDoubleClickTabs: ((TileKey) -> Void)?
    var onDragTabsMoved: ((TileKey, CGPoint) -> Void)?
    var onDragTabsEnded: ((TileKey, CGPoint) -> Void)?
    var onClickIcon: ((TileKey) -> Void)?

    private var tabBars: [TileKey: (panel: OverlayPanel, view: TabBarView)] = [:]
    private var icons: [TileKey: (panel: OverlayPanel, view: IconTileView)] = [:]
    private lazy var preview = OverlayPanel(content: PreviewView(), clickThrough: true)
    private var previewRect: CGRect?

    func update(tabBars models: [TileKey: (rect: CGRect, tabs: [TabModel])], icons iconModels: [IconModel]) {
        for (key, entry) in tabBars where models[key] == nil {
            entry.panel.orderOut(nil)
            tabBars[key] = nil
        }
        for (key, model) in models {
            let entry = tabBars[key] ?? makeTabBar(key)
            entry.view.tabs = model.tabs
            entry.panel.show(at: model.rect)
        }

        let wanted = Dictionary(uniqueKeysWithValues: iconModels.map { ($0.key, $0) })
        for (key, entry) in icons where wanted[key] == nil {
            entry.panel.orderOut(nil)
            icons[key] = nil
        }
        for model in iconModels {
            let entry = icons[model.key] ?? makeIcon(model.key)
            entry.view.model = model
            entry.panel.show(at: model.rect)
        }
    }

    func showPreview(_ rect: CGRect?) {
        guard rect != previewRect else { return }
        previewRect = rect
        if let rect {
            preview.show(at: rect)
        } else {
            preview.orderOut(nil)
        }
    }

    func hideAll() {
        update(tabBars: [:], icons: [])
        showPreview(nil)
    }

    private func makeTabBar(_ key: TileKey) -> (panel: OverlayPanel, view: TabBarView) {
        let view = TabBarView()
        view.onSelect = { [weak self] in self?.onSelectTab?($0) }
        view.onPullOut = { [weak self] in self?.onPullOut?($0) }
        view.onDoubleClick = { [weak self] in self?.onDoubleClickTabs?(key) }
        view.onDragMoved = { [weak self] in self?.onDragTabsMoved?(key, $0) }
        view.onDragEnded = { [weak self] in self?.onDragTabsEnded?(key, $0) }
        let entry = (panel: OverlayPanel(content: view), view: view)
        tabBars[key] = entry
        return entry
    }

    private func makeIcon(_ key: TileKey) -> (panel: OverlayPanel, view: IconTileView) {
        let view = IconTileView()
        view.onClick = { [weak self] in self?.onClickIcon?($0) }
        let entry = (panel: OverlayPanel(content: view), view: view)
        icons[key] = entry
        return entry
    }
}
