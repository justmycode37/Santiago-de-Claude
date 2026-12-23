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

struct MenuTripsTests {
    private func place(_ name: String) -> HistoryPlace { HistoryPlace(title: name, sub: "", kind: "station", origin: "kante", lat: 46.9, lon: 7.4, kanteID: nil) }

    @Test func theLatestTripsAreThereOnceAndFillTheRoom() {
        let name = "santiago.tests.menu-trips", history = SearchHistory(defaults: UserDefaults(suiteName: name) ?? .standard)
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }
        history.record(place: place("Thun"), now: 1)
        for (i, to) in ["Thun", "Basel", "Olten"].enumerated() { history.record(.trip(from: place("Bern"), to: place(to)), now: Double(i + 2)) }
        let all = history.log.list
        #expect(MenuTrips.recent(all, saved: []).map(\.item.title) == ["Bern → Olten", "Bern → Basel", "Bern → Thun"])
        #expect(MenuTrips.recent(all, saved: ["Bern → Basel"]).map(\.item.title) == ["Bern → Olten", "Bern → Thun"])
        #expect(MenuTrips.recent(all, saved: ["1", "2", "3", "4"]).count == 1)
        #expect(MenuTrips.recent(all, saved: Array(repeating: "x", count: 7)).isEmpty)
    }
}
