import CoreGraphics
import Testing
@testable import MWMCore

private let screen = CGRect(x: 0, y: 25, width: 1600, height: 1000)

private func noGaps() -> LayoutOptions {
    var options = LayoutOptions()
    options.gap = 0
    return options
}

@Suite struct DockingTests {
    @Test func startsWithDesktopOnly() {
        let ws = Workspace()
        #expect(ws.root === ws.desktop)
        #expect(ws.camera === ws.desktop)
        ws.addFloating(1, frame: CGRect(x: 100, y: 100, width: 400, height: 300))
        let layout = ws.layout(screen: screen)
        #expect(layout.floatingFrames[1] == CGRect(x: 100, y: 100, width: 400, height: 300))
        #expect(layout.visibleWindows == [1])
    }

    @Test func dockingBesideDesktopNestsAndRemovingCollapses() {
        let ws = Workspace()
        ws.addFloating(1, frame: .zero)
        #expect(ws.dock(1, beside: ws.desktop.id, edge: .right))
        #expect(ws.root.axis == .horizontal)
        #expect(ws.root.children.count == 2)
        #expect(ws.root.children[0] === ws.desktop)
        #expect(ws.camera === ws.root)
        #expect(!ws.isFloating(1))

        ws.remove(1)
        #expect(ws.root === ws.desktop)
        #expect(ws.camera === ws.desktop)
    }

    @Test func dockingAlongSameAxisInsertsSibling() {
        let ws = Workspace()
        ws.dock(1, beside: ws.desktop.id, edge: .right)
        let leaf1 = ws.leaf(for: 1)!
        ws.dock(2, beside: leaf1.id, edge: .right)
        #expect(ws.root.children.count == 3)
        #expect(ws.root.weights == [0.5, 0.25, 0.25])

        ws.dock(3, beside: leaf1.id, edge: .bottom)
        #expect(ws.root.children.count == 3)
        #expect(ws.root.children[1].axis == .vertical)
    }

    @Test func tabbingAcrossApps() {
        let ws = Workspace()
        ws.dock(1, beside: ws.desktop.id, edge: .right)
        let leaf = ws.leaf(for: 1)!
        ws.dock(2, beside: leaf.id, edge: .bottom)
        #expect(ws.tab(2, into: leaf.id))
        #expect(leaf.windows == [1, 2])
        #expect(leaf.activeWindow == 2)
        #expect(ws.root.children.count == 2, "empty split collapsed after tab moved out")

        let layout = ws.layout(screen: screen)
        let tile = layout.tile(nodeID: leaf.id)!
        #expect(tile.tabBarRect != nil)
        #expect(layout.visibleWindows.contains(2))
        #expect(!layout.visibleWindows.contains(1))

        ws.activate(1)
        #expect(ws.layout(screen: screen).visibleWindows.contains(1))
    }

    @Test func undockReturnsToFloating() {
        let ws = Workspace()
        ws.dock(1, beside: ws.desktop.id, edge: .left)
        ws.undock(1, frame: CGRect(x: 10, y: 40, width: 300, height: 200))
        #expect(ws.isFloating(1))
        #expect(ws.root === ws.desktop)
    }

    @Test func rotateSplit() {
        let ws = Workspace()
        ws.dock(1, beside: ws.desktop.id, edge: .right)
        #expect(ws.rotateSplit(containing: ws.leaf(for: 1)!.id))
        #expect(ws.root.axis == .vertical)
    }
}

@Suite struct LayoutTests {
    @Test func splitsDivideByWeight() {
        let ws = Workspace()
        ws.dock(1, beside: ws.desktop.id, edge: .right)
        let layout = ws.layout(screen: screen, options: noGaps())
        #expect(layout.desktopRect == CGRect(x: 0, y: 25, width: 800, height: 1000))
        #expect(layout.tile(for: 1)?.windowRect == CGRect(x: 800, y: 25, width: 800, height: 1000))
    }

    @Test func floatingWindowsScaleIntoDesktopTile() {
        let ws = Workspace()
        ws.addFloating(9, frame: CGRect(x: 0, y: 25, width: 800, height: 500))
        ws.dock(1, beside: ws.desktop.id, edge: .right)
        let layout = ws.layout(screen: screen, options: noGaps())
        #expect(layout.floatingFrames[9] == CGRect(x: 0, y: 25, width: 400, height: 500))
        let back = layout.desktopSpace(CGRect(x: 0, y: 25, width: 400, height: 500))
        #expect(back == CGRect(x: 0, y: 25, width: 800, height: 500))
    }

    @Test func deepNestingTurnsTilesIntoIcons() {
        let ws = Workspace()
        for window in WindowID(1)...6 {
            ws.dockWrappingCamera(window, edge: .right, fraction: 0.5)
        }
        let layout = ws.layout(screen: screen)
        #expect(layout.tile(for: 6)?.isIcon == false)
        #expect(layout.tile(nodeID: ws.desktop.id)?.isIcon == true)
        #expect(layout.desktopRect == nil)

        let view = ws.readableView(for: ws.desktop.id, screen: screen)!
        ws.navigate(to: view)
        let zoomed = ws.layout(screen: screen)
        #expect(zoomed.tile(nodeID: ws.desktop.id)?.isIcon == false)
        #expect(zoomed.tile(for: 6) == nil, "zoomed in past the outer tiles")
    }
}

@Suite struct NavigationTests {
    @Test func focusAndBack() {
        let ws = Workspace()
        ws.dock(1, beside: ws.desktop.id, edge: .right)
        let leaf = ws.leaf(for: 1)!
        ws.toggleFocus(leaf)
        #expect(ws.camera === leaf)
        let layout = ws.layout(screen: screen)
        #expect(layout.visibleWindows == [1])
        ws.toggleFocus(leaf)
        #expect(ws.camera === ws.root)
        #expect(ws.forward())
        #expect(ws.camera === leaf)
    }

    @Test func zoomOutThenInRetracesSteps() {
        let ws = Workspace()
        ws.dockWrappingCamera(1, edge: .right)
        ws.dockWrappingCamera(2, edge: .top)
        let outer = ws.root
        let inner = ws.desktop.parent!
        ws.navigate(to: ws.desktop)

        #expect(ws.zoomOut())
        #expect(ws.camera === inner)
        #expect(ws.zoomOut())
        #expect(ws.camera === outer)
        #expect(!ws.zoomOut())
        #expect(ws.zoomIn())
        #expect(ws.camera === inner)
        #expect(ws.zoomIn())
        #expect(ws.camera === ws.desktop)
    }

    @Test func savedFramesSurviveCollapse() {
        let ws = Workspace()
        ws.dock(1, beside: ws.desktop.id, edge: .right)
        ws.dock(2, beside: ws.leaf(for: 1)!.id, edge: .bottom)
        let split = ws.leaf(for: 2)!.parent!
        ws.navigate(to: split)
        let frame = ws.saveFrame(name: "Work")
        ws.overview()
        ws.remove(2)
        #expect(ws.goToFrame(id: frame.id))
        #expect(ws.camera === ws.leaf(for: 1))
    }

    @Test func closingFocusedWindowMovesCameraUp() {
        let ws = Workspace()
        ws.dock(1, beside: ws.desktop.id, edge: .right)
        ws.navigate(to: ws.leaf(for: 1)!)
        ws.remove(1)
        #expect(ws.camera === ws.desktop)
    }
}

@Suite struct DropTests {
    @Test func dropZones() {
        let ws = Workspace()
        ws.addFloating(1, frame: CGRect(x: 100, y: 100, width: 400, height: 300))
        ws.dock(2, beside: ws.desktop.id, edge: .right)
        let layout = ws.layout(screen: screen, options: noGaps())
        let leaf2 = ws.leaf(for: 2)!.id

        #expect(ws.dropTarget(for: 1, at: CGPoint(x: 1200, y: 500), layout: layout)?.action == .tab(leafID: leaf2))
        #expect(ws.dropTarget(for: 1, at: CGPoint(x: 1550, y: 500), layout: layout)?.action == .split(targetID: leaf2, edge: .right))
        #expect(ws.dropTarget(for: 1, at: CGPoint(x: 400, y: 500), layout: layout)?.action == .float)
        #expect(ws.dropTarget(for: 1, at: CGPoint(x: 400, y: 1024), layout: layout)?.action == .wrapView(edge: .bottom))
        #expect(ws.dropTarget(for: 1, at: CGPoint(x: 400, y: 10), layout: layout)?.action == .wrapView(edge: .top))
        #expect(ws.dropTarget(for: 2, at: CGPoint(x: 1200, y: 500), layout: layout) == nil, "own tile")
        #expect(ws.dropTarget(for: 2, at: CGPoint(x: 400, y: 500), layout: layout)?.action == .float, "pull out")
    }

    @Test func wrapViewAddsStripAroundEverything() {
        let ws = Workspace()
        ws.dock(1, beside: ws.desktop.id, edge: .right)
        let before = ws.root
        let layout = ws.layout(screen: screen)
        ws.addFloating(2, frame: .zero)
        #expect(ws.applyDrop(.wrapView(edge: .top), window: 2, frame: .zero, layout: layout))
        #expect(ws.root.axis == .vertical)
        #expect(ws.root.children[1] === before)
        #expect(ws.camera === ws.root)
    }
}

@Suite struct GroupMoveTests {
    /// Desktop | [1+2 tabbed] | 3, side by side.
    private func makeWorkspace() -> (Workspace, group: Node, other: Node) {
        let ws = Workspace()
        ws.dock(1, beside: ws.desktop.id, edge: .right)
        ws.dock(2, beside: ws.desktop.id, edge: .right)
        ws.tab(2, into: ws.leaf(for: 1)!.id)
        ws.dock(3, beside: ws.leaf(for: 1)!.id, edge: .right)
        ws.activate(1)
        return (ws, ws.leaf(for: 1)!, ws.leaf(for: 3)!)
    }

    @Test func groupMovesBesideAnotherTileAndKeepsItsTabs() {
        let (ws, group, other) = makeWorkspace()
        let layout = ws.layout(screen: screen)
        #expect(ws.applyGroupDrop(.split(targetID: other.id, edge: .bottom), windows: group.windows, active: 1, floatingFrames: [], layout: layout))
        let moved = ws.leaf(for: 1)!
        #expect(moved.windows == [1, 2])
        #expect(moved.activeWindow == 1)
        #expect(moved.parent === other.parent)
        #expect(moved.parent?.axis == .vertical)
        #expect(ws.root.children.count == 2, "old group tile removed")
    }

    @Test func groupMergesIntoAnotherGroup() {
        let (ws, group, other) = makeWorkspace()
        let layout = ws.layout(screen: screen)
        #expect(ws.applyGroupDrop(.tab(leafID: other.id), windows: group.windows, active: 1, floatingFrames: [], layout: layout))
        #expect(other.windows == [3, 1, 2])
        #expect(other.activeWindow == 1)
    }

    @Test func groupBecomesStripAcrossView() {
        let (ws, group, _) = makeWorkspace()
        let layout = ws.layout(screen: screen)
        #expect(ws.applyGroupDrop(.wrapView(edge: .top), windows: group.windows, active: 2, floatingFrames: [], layout: layout))
        #expect(ws.root.axis == .vertical)
        #expect(ws.root.children[0].windows == [1, 2])
        #expect(ws.root.children[0].activeWindow == 2)
    }

    @Test func droppingGroupOnDesktopUngroupsIt() {
        let (ws, group, _) = makeWorkspace()
        let layout = ws.layout(screen: screen)
        let frames = [CGRect(x: 50, y: 60, width: 300, height: 200), CGRect(x: 80, y: 90, width: 300, height: 200)]
        #expect(ws.applyGroupDrop(.float, windows: group.windows, active: 1, floatingFrames: frames, layout: layout))
        #expect(ws.isFloating(1) && ws.isFloating(2))
        #expect(ws.leaf(for: 1) == nil)
    }

    @Test func groupDropTargets() {
        let (ws, group, other) = makeWorkspace()
        let layout = ws.layout(screen: screen)
        let own = layout.tile(nodeID: group.id)!.rect
        let target = layout.tile(nodeID: other.id)!.rect
        #expect(ws.dropTarget(forGroup: group.id, at: CGPoint(x: own.midX, y: own.midY), layout: layout) == nil)
        #expect(ws.dropTarget(forGroup: group.id, at: CGPoint(x: own.maxX - 5, y: own.midY), layout: layout) == nil)
        #expect(ws.dropTarget(forGroup: group.id, at: CGPoint(x: target.midX, y: target.midY), layout: layout)?.action == .tab(leafID: other.id))
        #expect(ws.dropTarget(forGroup: group.id, at: CGPoint(x: 100, y: 500), layout: layout)?.action == .float)
    }

    @Test func groupArrivingFromAnotherDisplay() {
        let source = Workspace()
        source.dock(1, beside: source.desktop.id, edge: .right)
        source.dock(2, beside: source.desktop.id, edge: .right)
        source.tab(2, into: source.leaf(for: 1)!.id)
        let windows = source.leaf(for: 1)!.windows
        windows.forEach(source.remove)

        let destination = Workspace()
        let layout = destination.layout(screen: screen)
        #expect(destination.dropTarget(forGroup: nil, at: CGPoint(x: 1598, y: 500), layout: layout)?.action == .wrapView(edge: .right))
        #expect(destination.applyGroupDrop(.wrapView(edge: .right), windows: windows, active: 2, floatingFrames: [], layout: layout))
        #expect(destination.leaf(for: 2)?.windows == [1, 2])
        #expect(source.root === source.desktop)
    }
}

@Suite struct ResizeTests {
    @Test func draggingSharedEdgeUpdatesWeights() {
        let ws = Workspace()
        ws.dock(1, beside: ws.desktop.id, edge: .right)
        let layout = ws.layout(screen: screen, options: noGaps())
        let old = layout.tile(for: 1)!.windowRect
        let resized = CGRect(x: old.minX - 400, y: old.minY, width: old.width + 400, height: old.height)
        #expect(ws.applyResize(of: 1, to: resized, layout: layout))
        #expect(ws.root.weights == [0.25, 0.75])
    }
}
