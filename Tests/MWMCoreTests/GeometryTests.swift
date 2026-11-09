import CoreGraphics
import Testing
import MWMCore

/// Built-in display, a portrait monitor to its right, and a wide monitor to
/// its left, in top-left-origin coordinates.
private let builtIn = CGRect(x: 0, y: 0, width: 1512, height: 982)
private let portrait = CGRect(x: 1512, y: -1393, width: 1440, height: 2560)
private let wide = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
private let screens = [builtIn, portrait, wide]

@Suite struct GeometryTests {
    @Test func bestScreenPicksLargestOverlap() {
        #expect(Geometry.bestScreen(for: CGRect(x: -1280, y: 30, width: 1281, height: 1410), among: screens) == 2)
        #expect(Geometry.bestScreen(for: CGRect(x: 1400, y: 100, width: 900, height: 600), among: screens) == 1)
        #expect(Geometry.bestScreen(for: CGRect(x: 5000, y: 5000, width: 100, height: 100), among: screens) == 1)
    }

    @Test func screenContainingPoint() {
        #expect(Geometry.screen(containing: CGPoint(x: 2000, y: -1000), among: screens) == 1)
        #expect(Geometry.screen(containing: CGPoint(x: -10, y: 10), among: screens) == 2)
    }

    @Test func parkingNeverSpillsOntoAnotherDisplay() {
        let size = CGSize(width: 948, height: 618)
        for preferred in screens {
            let origin = Geometry.parkingOrigin(for: size, preferring: preferred, screens: screens)
            let parked = CGRect(origin: origin, size: size)
            let visible = screens.reduce(CGFloat(0)) { total, screen in
                let overlap = screen.intersection(parked)
                return total + (overlap.isNull ? 0 : overlap.width * overlap.height)
            }
            #expect(visible <= 4, "parked at \(origin) for \(preferred)")
        }
    }

    @Test func parkingPrefersOwnScreenWhenClear() {
        let origin = Geometry.parkingOrigin(for: CGSize(width: 500, height: 400), preferring: portrait, screens: screens)
        #expect(origin == CGPoint(x: portrait.maxX - 1, y: portrait.maxY - 1))
    }
}
