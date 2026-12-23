// LOGIC_TEST
import CoreGraphics
import Foundation
import Testing
@testable import Santiago

struct PagePathsTests {
    @Test func whatNeedsTheMapGoesThere() {
        var p = PagePaths<String>()
        #expect(p.open("board", needsMap: false, on: .now) == .now)
        #expect(p.open("guide", needsMap: true, on: .now) == .map)
        #expect(p[.now] == ["board"])
        #expect(p[.map] == ["guide"])
        #expect(p[.explore].isEmpty)
        #expect(p.everywhere == ["board", "guide"])
    }

    @Test func nothingIsLaidOverItself() {
        var p = PagePaths<String>()
        _ = p.open("guide", needsMap: true, on: .now)
        #expect(p.open("guide", needsMap: true, on: .explore) == .map)
        #expect(p[.map] == ["guide"])
    }

    @Test func aTripMovesToTheMap() {
        var p = PagePaths<String>()
        p[.now] = ["journeys", "journey"]
        p[.map] = ["place"]
        p.moveToMap(from: .now)
        #expect(p[.map] == ["journeys", "journey"])
        #expect(p[.now].isEmpty)
        p.moveToMap(from: .explore)
        #expect(p[.map] == ["journeys", "journey"], "nothing to show leaves the map as it is")
        p.moveToMap(from: .map)
        #expect(p[.map] == ["journeys", "journey"])
    }

    @Test func aTripIsLeftOnceItIsNowhere() {
        var on = PagePaths<String>(), now = PagePaths<String>()
        on[.now] = ["journeys", "journey"]
        func isLeft() -> Bool { on.isLeft(in: now) { $0.hasPrefix("journey") } }
        now[.now] = ["journeys"]
        #expect(!isLeft())
        now[.now] = []
        #expect(isLeft())
        now[.explore] = ["journeys"]
        #expect(!isLeft(), "still open on another page")
        now = on
        now.moveToMap(from: .now)
        #expect(!isLeft(), "it goes on over the map")
        on = now
        now[.map] = []
        #expect(!isLeft(), "the map's sheet sees to its own")
    }

    @Test func thereIsOneTripAtATime() {
        func isTrip(_ r: String) -> Bool { r.hasPrefix("journey") }
        var p = PagePaths<String>()
        p[.now] = ["place", "journeys", "journey"]
        var old = p
        p[.map] = ["journeys"]
        p.keepOne(since: old, isTrip)
        #expect(p[.map] == ["journeys"])
        #expect(p[.now] == ["place"], "it leaves the page it was on")
        old = p
        p[.explore] = ["place"]
        p.keepOne(since: old, isTrip)
        #expect(p[.map] == ["journeys"], "nothing else does that")
    }

    @Test func backFromTheMapToWhereItCameFrom() {
        var p = PagePaths<String>()
        p[.now] = ["journeys", "journey"]
        p.moveToMap(from: .now)
        p[.map].append("vehicle")
        p.moveFromMap(to: .now) { $0 != "vehicle" }
        #expect(p[.now] == ["journeys", "journey"])
        #expect(p[.map].isEmpty)
    }

    @Test func removedOnEveryPage() {
        var p = PagePaths<String>()
        p[.now] = ["a", "b"]
        p[.explore] = ["b"]
        p.removeAll { $0 == "b" }
        #expect(p[.now] == ["a"])
        #expect(p.everywhere == ["a"])
        var empty = PagePaths<String>()
        empty[.map] = []
        #expect(empty == PagePaths())
    }
}

struct MenuProgressTests {
    @Test func followsTheFinger() {
        let half = MenuProgress.width / 2
        #expect(MenuProgress.at(0, moved: half, isRightToLeft: false) == 0.5)
        #expect(MenuProgress.at(1, moved: -half, isRightToLeft: false) == 0.5)
        #expect(MenuProgress.at(0, moved: -half, isRightToLeft: true) == 0.5)
        #expect(MenuProgress.at(0, moved: 2000, isRightToLeft: false) == 1)
        #expect(MenuProgress.at(0, moved: -20, isRightToLeft: false) == 0)
    }

    @Test func aFlickIsEnough() {
        #expect(MenuProgress.opens(0.6, speed: 0, isRightToLeft: false))
        #expect(!MenuProgress.opens(0.4, speed: 0, isRightToLeft: false))
        #expect(MenuProgress.opens(0.15, speed: 900, isRightToLeft: false))
        #expect(!MenuProgress.opens(0.9, speed: -900, isRightToLeft: false))
        #expect(MenuProgress.opens(0.15, speed: -900, isRightToLeft: true))
    }

    @Test func scrollingIsLeftAlone() {
        #expect(MenuProgress.begins(CGPoint(x: 300, y: 40), isOpen: false, isRightToLeft: false))
        #expect(!MenuProgress.begins(CGPoint(x: 300, y: 280), isOpen: false, isRightToLeft: false))
        #expect(!MenuProgress.begins(CGPoint(x: -300, y: 0), isOpen: false, isRightToLeft: false))
        #expect(MenuProgress.begins(CGPoint(x: -300, y: 0), isOpen: true, isRightToLeft: false))
        #expect(MenuProgress.begins(CGPoint(x: -300, y: 0), isOpen: false, isRightToLeft: true))
    }
}
