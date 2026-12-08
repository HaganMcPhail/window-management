import CoreGraphics
import Testing
import WindowManagementCore

/// Work areas from the real setup: wide monitor on the left, built-in in the
/// middle, portrait monitor on the right (top-left-origin coordinates).
private let wide = CGRect(x: -2560, y: 30, width: 2560, height: 1410)
private let builtIn = CGRect(x: 0, y: 33, width: 1512, height: 949)
private let portrait = CGRect(x: 1512, y: -1363, width: 1440, height: 2530)
private let screens = [builtIn, portrait, wide]

@Suite struct SnapTests {
    private let area = builtIn
    private let floating = CGRect(x: 300, y: 200, width: 700, height: 500)

    @Test func halvesAndFill() {
        #expect(Snap.position(for: .left, current: floating, in: area) == .leftHalf)
        #expect(Snap.position(for: .right, current: floating, in: area) == .rightHalf)
        #expect(Snap.position(for: .top, current: floating, in: area) == .topHalf)
        #expect(Snap.position(for: .bottom, current: floating, in: area) == .bottomHalf)
        #expect(Snap.position(for: .fill, current: floating, in: area) == .fill)

        #expect(SnapPosition.leftHalf.rect(in: area) == CGRect(x: 0, y: 33, width: 756, height: 949))
        #expect(SnapPosition.rightHalf.rect(in: area) == CGRect(x: 756, y: 33, width: 756, height: 949))
        #expect(SnapPosition.topHalf.rect(in: area) == CGRect(x: 0, y: 33, width: 1512, height: 475))
        #expect(SnapPosition.bottomHalf.rect(in: area) == CGRect(x: 0, y: 507, width: 1512, height: 475))
        #expect(SnapPosition.fill.rect(in: area) == area)
    }

    @Test func repeatedPressesCycleHalfThirdTwoThirds() {
        let half = SnapPosition.leftHalf.rect(in: area)
        #expect(Snap.position(for: .left, current: half, in: area) == .leftThird)
        let third = SnapPosition.leftThird.rect(in: area)
        #expect(third == CGRect(x: 0, y: 33, width: 504, height: 949))
        #expect(Snap.position(for: .left, current: third, in: area) == .leftTwoThirds)
        let twoThirds = SnapPosition.leftTwoThirds.rect(in: area)
        #expect(twoThirds == CGRect(x: 0, y: 33, width: 1008, height: 949))
        #expect(Snap.position(for: .left, current: twoThirds, in: area) == .leftHalf)

        let rightHalf = SnapPosition.rightHalf.rect(in: area)
        #expect(Snap.position(for: .right, current: rightHalf, in: area) == .rightThird)
        #expect(SnapPosition.rightThird.rect(in: area) == CGRect(x: 1008, y: 33, width: 504, height: 949))
        let rightThird = SnapPosition.rightThird.rect(in: area)
        #expect(Snap.position(for: .right, current: rightThird, in: area) == .rightTwoThirds)
        #expect(SnapPosition.rightTwoThirds.rect(in: area) == CGRect(x: 504, y: 33, width: 1008, height: 949))
        #expect(Snap.position(for: .right, current: SnapPosition.rightTwoThirds.rect(in: area), in: area) == .rightHalf)
    }

    @Test func repeatWorksForWindowsThatResizeInSteps() {
        // Terminals snap to whole character cells, so they land a little short.
        let landed = CGRect(x: 0, y: 33, width: 749, height: 940)
        #expect(Snap.position(for: .left, current: landed, in: area) == .leftHalf)
        #expect(Snap.position(for: .left, current: landed, in: area, previous: .leftHalf, previousFrame: landed) == .leftThird)
        let moved = landed.offsetBy(dx: 200, dy: 0)
        #expect(Snap.position(for: .left, current: moved, in: area, previous: .leftHalf, previousFrame: landed) == .leftHalf)
    }

    @Test func switchingSidesStartsAtHalf() {
        let leftHalf = SnapPosition.leftHalf.rect(in: area)
        #expect(Snap.position(for: .right, current: leftHalf, in: area, previous: .leftHalf, previousFrame: leftHalf) == .rightHalf)
    }
}

@Suite struct DisplayTests {
    @Test func neighborsFollowPhysicalArrangement() {
        #expect(Displays.neighbor(of: 0, toThe: .left, among: screens) == 2)
        #expect(Displays.neighbor(of: 0, toThe: .right, among: screens) == 1)
        #expect(Displays.neighbor(of: 1, toThe: .left, among: screens) == 0)
        #expect(Displays.neighbor(of: 2, toThe: .right, among: screens) == 0)
        #expect(Displays.neighbor(of: 2, toThe: .left, among: screens) == nil)
        #expect(Displays.neighbor(of: 1, toThe: .right, among: screens) == nil)
    }

    @Test func bestScreenPicksLargestOverlap() {
        #expect(Displays.bestScreen(for: CGRect(x: -1280, y: 30, width: 1281, height: 1410), among: screens) == 2)
        #expect(Displays.bestScreen(for: CGRect(x: 1400, y: 100, width: 900, height: 600), among: screens) == 1)
    }

    @Test func transferKeepsSnappedPlacement() {
        let leftHalf = SnapPosition.leftHalf.rect(in: builtIn)
        #expect(Displays.transfer(leftHalf, from: builtIn, to: wide) == SnapPosition.leftHalf.rect(in: wide))
        #expect(Displays.transfer(builtIn, from: builtIn, to: portrait) == portrait)
    }

    @Test func transferKeepsWindowOnTarget() {
        let big = CGRect(x: -2560, y: 30, width: 2560, height: 1410)
        let moved = Displays.transfer(big, from: wide, to: builtIn)
        #expect(builtIn.contains(moved))
    }
}
