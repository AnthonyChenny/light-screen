import CoreGraphics
import Testing

@testable import LightScreen

struct LayoutPlannerTests {
    private let desktop = CGRect(x: 0, y: 24, width: 1200, height: 800)

    private func screen(_ id: String, _ frame: CGRect, visible: CGRect? = nil) -> DisplayInfo {
        DisplayInfo(id: id, name: "Display", frame: frame, visible: visible ?? frame, isBuiltin: false)
    }

    private func window(_ id: UInt32, _ frame: CGRect, app: String = "com.example.Editor") -> LiveWindow {
        LiveWindow(id: id, app: app, name: "编辑器", frame: frame)
    }

    @Test func intersectionUsesDisplayPointsAndRejectsOffScreenWindows() {
        let left = screen("left", CGRect(x: -1440, y: -100, width: 1440, height: 900))
        let above = screen("above", CGRect(x: 0, y: -900, width: 1440, height: 900))
        let builtin = screen("builtin", desktop)
        let screens = [builtin, left, above]
        #expect(LayoutPlanner.display(for: CGRect(x: -250, y: 40, width: 320, height: 380), in: screens)?.id == "left")
        #expect(LayoutPlanner.display(for: CGRect(x: 20, y: -310, width: 320, height: 380), in: screens)?.id == "above")
        #expect(LayoutPlanner.display(for: CGRect(x: 5000, y: 0, width: 100, height: 100), in: screens) == nil)
    }

    @Test func placementScalesWithinVisibleAreaAfterResolutionAndDockChanges() {
        let left = screen(
            "left", CGRect(x: -1200, y: -80, width: 1200, height: 900),
            visible: CGRect(x: -1120, y: -56, width: 1120, height: 840))
        let original = CGRect(x: -1008, y: 28, width: 560, height: 420)
        let saved = LayoutPlanner.capture(original, on: left)
        #expect(LayoutPlanner.resolve(saved, on: [left]) == original)
        let moved = screen(
            "left", CGRect(x: 50, y: -1500, width: 2000, height: 1200),
            visible: CGRect(x: 50, y: -1480, width: 2000, height: 1100))
        #expect(LayoutPlanner.resolve(saved, on: [moved]) == CGRect(x: 250, y: -1370, width: 1000, height: 550))
        #expect(LayoutPlanner.resolve(saved, on: []) == nil)
        let partial = CGRect(x: -1500, y: -150, width: 1600, height: 1200)
        #expect(LayoutPlanner.resolve(LayoutPlanner.capture(partial, on: left), on: [left]) == left.visible)
    }

    @Test func rulesCoverTheScreenWithoutOverlapAndHonorLimit() {
        for kind in LayoutKind.allCases {
            for count in 1...4 {
                let tiles = LayoutPlanner.tiles(TileRule(kind: kind, limit: 4), count: count, in: desktop)
                #expect(tiles.count == count)
                #expect(tiles.reduce(CGRect.null) { $0.union($1) } == desktop)
                for (i, tile) in tiles.enumerated() {
                    #expect(desktop.contains(tile))
                    #expect(tile.width > 0 && tile.height > 0)
                    for other in tiles.dropFirst(i + 1) {
                        #expect(tile.intersection(other).isEmpty)
                    }
                }
            }
            #expect(LayoutPlanner.tiles(TileRule(kind: kind, limit: 2), count: 8, in: desktop).count == 2)
        }
        #expect(LayoutPlanner.tiles(TileRule(), count: 0, in: desktop).isEmpty)
    }

    @Test func primaryRegionAndGridHaveDistinctFourWindowShapes() {
        let grid = LayoutPlanner.tiles(TileRule(kind: .grid, limit: 4), count: 4, in: desktop)
        let side = LayoutPlanner.tiles(TileRule(kind: .side, limit: 4), count: 4, in: desktop)
        #expect(grid[0].width == grid[1].width)
        #expect(grid[0].height == grid[2].height)
        #expect(side[0].width > side[1].width)
        #expect(side[0].height == desktop.height)
        #expect(Set(side.dropFirst().map(\.minX)).count == 1)

        let portrait = CGRect(x: -800, y: 0, width: 800, height: 1200)
        let vertical = LayoutPlanner.tiles(TileRule(kind: .side, limit: 4), count: 3, in: portrait)
        #expect(vertical[0].width == 800)
        #expect(vertical[0].height > vertical[1].height)
        #expect(vertical[1].minY == vertical[2].minY)
    }

    @Test func sessionSlotsWinAndUnpluggedScreenCannotClaimLiveWindow() {
        let screenA = screen("left", desktop)
        let answers = LayoutPlanner.tiles(TileRule(kind: .columns, limit: 2), count: 2, in: desktop)
        let windows = [window(42, answers[1]), window(7, answers[0])]
        let saved = answers.map {
            Slot(app: windows[0].app, name: "编辑器", placement: LayoutPlanner.capture($0, on: screenA))
        }
        #expect(
            LayoutPlanner.match(slots: saved, windows: windows, previous: [:], displays: [screenA]) == [0: 7, 1: 42])
        #expect(
            LayoutPlanner.match(slots: saved, windows: windows, previous: [0: 42], displays: [screenA]) == [
                0: 42, 1: 7,
            ])

        let absent = Slot(
            app: windows[0].app, name: "编辑器",
            placement: Placement(displayID: "right", unit: CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(
            LayoutPlanner.match(
                slots: [absent, saved[0]], windows: [windows[1]], previous: [0: 7], displays: [screenA]) == [1: 7])
        #expect(
            LayoutPlanner.match(
                slots: saved, windows: [window(7, desktop, app: "another")], previous: [0: 7], displays: [screenA]
            ).isEmpty)
    }

    @Test func preservesRatioAndRespectsSpaceUserLeftEmpty() {
        let left = CGRect(x: -1200, y: 30, width: 720, height: 800)
        let right = CGRect(x: -480, y: 30, width: 480, height: 800)
        let both = [left, right]
        #expect(LayoutPlanner.reflow(both, occupied: [0, 1]) == [0: left, 1: right])
        #expect(LayoutPlanner.reflow(both, occupied: [0]) == [0: left.union(right)])
        #expect(LayoutPlanner.reflow(both, occupied: [1]) == [1: left.union(right)])
        #expect(LayoutPlanner.reflow(both, occupied: []).isEmpty)
        let separated = [left, right.offsetBy(dx: 85, dy: 0)]
        #expect(LayoutPlanner.reflow(separated, occupied: [0]) == [0: left])
        let overlapping = [left, right.offsetBy(dx: -100, dy: 0)]
        #expect(LayoutPlanner.reflow(overlapping, occupied: [0]) == [0: left])
    }

    @Test func reflowsWholeMissingColumnAndPartialSideWithoutCrossingOtherWindows() {
        let three = LayoutPlanner.tiles(TileRule(kind: .side, limit: 3), count: 3, in: desktop)
        let missingBottom = LayoutPlanner.reflow(three, occupied: [0, 1])
        #expect(missingBottom[0] == three[0])
        #expect(missingBottom[1] == three[1].union(three[2]))
        let onlySecondary = LayoutPlanner.reflow(three, occupied: [2])
        #expect(onlySecondary[2] == desktop)
        let missingPrimary = LayoutPlanner.reflow(three, occupied: [1, 2])
        #expect(missingPrimary[1]?.width == desktop.width)
        #expect(missingPrimary[2]?.width == desktop.width)
        #expect(missingPrimary[1]?.maxY == three[1].maxY)
    }
}
