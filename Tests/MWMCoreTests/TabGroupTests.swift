import CoreGraphics
import Testing
import MWMCore

@Suite struct TabGroupTests {
    private let frame = CGRect(x: 100, y: 100, width: 800, height: 600)

    @Test func joiningCreatesGroupInTargetsFrame() {
        let groups = TabGroups(barHeight: 28)
        let result = groups.join(1, with: 2, targetFrame: frame)
        #expect(result?.group.windows == [2, 1])
        #expect(result?.group.active == 1)
        #expect(result?.removal == .notGrouped)
        let group = groups.group(containing: 1)!
        #expect(group.barRect(height: 28) == CGRect(x: 100, y: 100, width: 800, height: 28))
        #expect(group.windowRect(barHeight: 28) == CGRect(x: 100, y: 128, width: 800, height: 572))
    }

    @Test func joiningExistingGroupAppends() {
        let groups = TabGroups()
        groups.join(1, with: 2, targetFrame: frame)
        groups.join(3, with: 1, targetFrame: .zero)
        #expect(groups.groups.count == 1)
        #expect(groups.group(containing: 3)?.windows == [2, 1, 3])
        #expect(groups.group(containing: 3)?.frame == frame)
        #expect(groups.join(3, with: 2, targetFrame: .zero) == nil, "already together")
    }

    @Test func movingLastButOneOutDissolvesOldGroup() {
        let groups = TabGroups()
        groups.join(1, with: 2, targetFrame: frame)
        let result = groups.join(1, with: 9, targetFrame: .zero)
        #expect(result?.removal == .dissolved(remaining: 2, frame: frame))
        #expect(groups.group(containing: 2) == nil)
        #expect(groups.group(containing: 9)?.windows == [9, 1])
    }

    @Test func removingActiveTabActivatesAnother() {
        let groups = TabGroups()
        groups.join(1, with: 2, targetFrame: frame)
        groups.join(3, with: 2, targetFrame: frame)
        let id = groups.group(containing: 3)!.id
        #expect(groups.remove(3) == .removed(groupID: id))
        #expect(groups.group(containing: 2)?.active == 2)
        #expect(groups.remove(1) == .dissolved(remaining: 2, frame: frame))
        #expect(groups.groups.isEmpty)
        #expect(groups.remove(2) == .notGrouped)
    }

    @Test func cyclingWraps() {
        let groups = TabGroups()
        groups.join(1, with: 2, targetFrame: frame)
        groups.join(3, with: 2, targetFrame: frame)
        #expect(groups.group(containing: 1)?.active == 3)
        #expect(groups.cycle(groupOf: 1, by: 1) == 2)
        #expect(groups.cycle(groupOf: 1, by: -1) == 3)
        #expect(groups.cycle(groupOf: 1, by: -1) == 1)
    }

    @Test func mergingGroupsKeepsSourceActiveTab() {
        let groups = TabGroups()
        groups.join(1, with: 2, targetFrame: frame)
        groups.join(3, with: 4, targetFrame: CGRect(x: 0, y: 0, width: 10, height: 10))
        groups.activate(2)
        let source = groups.group(containing: 1)!.id
        let merged = groups.merge(source, with: 4, targetFrame: .zero)
        #expect(merged?.windows == [4, 3, 2, 1])
        #expect(merged?.active == 2)
        #expect(groups.groups.count == 1)
    }

    @Test func outerFrameAddsBarAboveWindow() {
        let groups = TabGroups(barHeight: 28)
        #expect(groups.outerFrame(forWindowFrame: CGRect(x: 0, y: 128, width: 500, height: 400)) == CGRect(x: 0, y: 100, width: 500, height: 428))
    }
}

@Suite struct WindowPickerTests {
    private let left = PickCandidate(window: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 400))
    private let right = PickCandidate(window: 2, frame: CGRect(x: 800, y: 0, width: 400, height: 400))
    private let below = PickCandidate(window: 3, frame: CGRect(x: 400, y: 600, width: 400, height: 300))
    private let farRightLow = PickCandidate(window: 4, frame: CGRect(x: 900, y: 900, width: 300, height: 300))

    @Test func initialPrefersWindowUnderneath() {
        let source = CGRect(x: 850, y: 50, width: 300, height: 300)
        #expect(WindowPicker.initial(for: source, candidates: [left, right, below]) == 2)
        let lonely = CGRect(x: 420, y: 420, width: 100, height: 100)
        #expect(WindowPicker.initial(for: lonely, candidates: [left, right, below]) == 3)
    }

    @Test func arrowsMoveSpatially() {
        let all = [left, right, below, farRightLow]
        #expect(WindowPicker.step(from: left.frame, toward: .right, candidates: all) == 2)
        #expect(WindowPicker.step(from: right.frame, toward: .left, candidates: all) == 1)
        #expect(WindowPicker.step(from: right.frame, toward: .down, candidates: all) == 4)
        #expect(WindowPicker.step(from: below.frame, toward: .up, candidates: all) == 1)
        #expect(WindowPicker.step(from: left.frame, toward: .left, candidates: all) == nil)
    }
}
