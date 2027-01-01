// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class EventsTests: XCTestCase {
    private func event(_ id: String, cat: EventKind = .language, when: String = "Tuesdays, 09:30–11:30",
                       through: String? = nil,
                       tags: [String] = [], lat: Double = 47.0, lon: Double = 8.0,
                       area: Bool? = nil) -> CommunityEvent
    {
        CommunityEvent(
            id: id,
            cat: cat,
            title: id,
            lat: lat,
            lon: lon,
            city: "Zürich",
            venue: "Venue 1",
            when: when,
            through: through,
            cost: "Free",
            attendance: "Drop in",
            about: "",
            audience: "",
            tags: tags,
            url: "https://example.ch",
            areaOnly: area
        )
    }

    /// 2026-12-08 12:00 Swiss time
    private var now: Date { EventDates.iso("2026-12-08T12:00:00+01:00")! }

    func testTheBundledFormatParses() throws {
        let json = """
        [{"id":"a","cat":"food","title":"Free dinner","lat":47.37,"lon":8.54,"city":"Zürich","venue":"Speak-Out","when":"Weekdays from 20:00",
          "cost":"Free meal","attendance":"Drop in","about":"A meal","audience":"Everyone","tags":["free-food"],"url":"https://x.ch"},
         {"id":"b","cat":"language","title":"German","lat":47.4,"lon":8.5,"city":"Bern","venue":"V","when":"23 Nov 2026 · 14 - 19 Uhr","through":"2026-11-23T23:59:59+01:00",
          "cost":"Free","attendance":"None","about":"x","audience":"y","tags":["newcomers","language"],"url":"https://y.ch","image":"event-images/bern/a.webp","areaOnly":true}]
        """
        let events = EventsStore.parse(Data(json.utf8))
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].cat, .food)
        XCTAssertNil(events[0].end)
        XCTAssertEqual(events[1].areaOnly, true)
        XCTAssertEqual(
            events[1].imageURL?.absoluteString,
            "https://justmycode37.github.io/Santiago-de-Claude/event-images/bern/a.webp"
        )
    }

    func testASeriesIsOneRowAtItsNextDate() {
        func film(_ id: String,
                  _ when: String) -> CommunityEvent
        {
            var e = event(id, when: when); e.title = "Film night"; return e
        }
        let all = [
            film("feb", "23 Feb 2027 · 20:30–23:00"),
            film("jan", "26 Jan 2027 · 20:30–23:00"),
            film("dec", "12 Dec 2026 · 20:30–23:00"),
            event("café"),
            event("near", when: "12 Jan 2027 · 18:00–19:00", lat: 46.91)
        ]
        let here = CLLocationCoordinate2D(latitude: 46.9, longitude: 8.0)
        let nearest = EventList.arrange(all, query: "", range: nil, order: .nearest, here: here, now: now)
        XCTAssertEqual(nearest.map(\.id), ["near", "dec", "café"])
        XCTAssertEqual(nearest.map(\.more), [0, 2, 0])
        XCTAssertTrue(
            nearest.allSatisfy { $0.when == $0.event.whenLine && $0.place.hasSuffix(" · Venue 1 · Zürich") },
            "the rows' lines are ready"
        )
        XCTAssertEqual(nearest[0].worded(withDistance: false).place, "Venue 1 · Zürich")
        XCTAssertEqual(
            EventList.arrange(all, query: "", range: nil, order: .soonest, here: here, now: now).map(\.id),
            ["dec", "near", "café"]
        )
        let february = (
            from: EventDates.iso("2027-02-01T00:00:00+01:00")!,
            to: EventDates.iso("2027-02-28T23:59:59+01:00")!
        )
        XCTAssertEqual(
            EventList
                .arrange([all[0], all[1]], query: "film", range: february, order: .nearest, here: here, now: now)
                .map(\.id),
            ["feb"]
        )
    }

    func testAnOrganisersDateIsSortedAndFoldedToo() {
        func talk(_ id: String,
                  _ when: String) -> CommunityEvent
        {
            var e = event(id, when: when); e.title = "Talk"; return e
        }
        let all = [
            event("weekly"),
            talk("b", "12 Feb 2027 · 13.30 - 16.30 Uhr"),
            talk("a", "05 Feb 2027 · 13.30 - 16.30 Uhr"),
            event("course", when: "05 Dec 2025 – 31 Dec 2026 · Session times by arrangement"),
            event("late", when: "1 Mar 2027 · 10:00–11:00")
        ]
        let rows = EventList.arrange(
            all,
            query: "",
            range: nil,
            order: .soonest,
            here: .init(latitude: 47, longitude: 8),
            now: now
        )
        XCTAssertEqual(rows.map(\.id), ["course", "a", "late", "weekly"])
        XCTAssertEqual(rows.map(\.more), [0, 1, 0, 0])
    }

    func testEndedEventsAreLeftOut() {
        let over = event("over", through: "2026-12-07T23:59:59+01:00")
        let today = event("today", through: "2026-12-08T23:59:59+01:00")
        let goesOn = event("goes-on")
        let shown = EventFilter.visible([over, today, goesOn], tags: [], newcomer: true, now: now)
        XCTAssertEqual(shown.map(\.id), ["today", "goes-on"])
    }

    func testTagsPickEventsAndNoneShowsEvery() {
        let food = event("food", cat: .food, tags: ["free-food"])
        let women = event("women", cat: .community, tags: ["women"])
        let sport = event("sport", cat: .sport, tags: ["adaptive-sport"])
        let all = [food, women, sport]
        XCTAssertEqual(EventFilter.visible(all, tags: [], newcomer: false, now: now).count, 3)
        XCTAssertEqual(
            EventFilter.visible(all, tags: ["free-food", "women"], newcomer: false, now: now).map(\.id),
            ["food", "women"]
        )
        XCTAssertEqual(EventFilter.visible(all, tags: ["blind-low-vision"], newcomer: false, now: now), [])
    }

    func testEventsForNewcomersOnlyShowToNewcomers() {
        let course = event("course", tags: ["newcomers", "language"])
        let cafe = event("cafe", cat: .community, tags: ["community"])
        XCTAssertEqual(EventFilter.visible([course, cafe], tags: [], newcomer: false, now: now).map(\.id), ["cafe"])
        XCTAssertEqual(
            EventFilter.visible([course, cafe], tags: [], newcomer: true, now: now).map(\.id),
            ["course", "cafe"]
        )
    }

    func testSettingsTagsFeedTheFilter() {
        var s = Settings()
        s.lowVision = true
        let bbz = event("bbz", cat: .community, tags: ["blind-low-vision"])
        let other = event("other", tags: ["women"])
        XCTAssertEqual(
            EventFilter.visible([bbz, other], tags: s.eventTags, newcomer: s.newcomer, now: now).map(\.id),
            ["bbz"]
        )
    }

    func testReadingDatesFromText() throws {
        let one = try XCTUnwrap(EventDates.span("23 Nov 2026 · 14 - 19 Uhr"))
        XCTAssertEqual(SwissDate.key(one.start), "2026-11-23")
        XCTAssertEqual(one.start, one.end)
        let long = try XCTUnwrap(EventDates.span("05 Dec 2025 – 31 Dec 2026 · Session times by arrangement"))
        XCTAssertEqual(SwissDate.key(long.start), "2025-12-05")
        XCTAssertEqual(SwissDate.key(long.end), "2026-12-31")
        let full = try XCTUnwrap(EventDates.span("10 December 2026 from 14:30"))
        XCTAssertEqual(SwissDate.key(full.start), "2026-12-10")
        XCTAssertNil(EventDates.span("Tuesdays, 09:30–11:30"))
        let french = try XCTUnwrap(EventDates.span("lundi 31 août 2026 - jeudi 17 juin 2027"))
        XCTAssertEqual(EventDates.calendar.component(.month, from: french.start), 8)
        XCTAssertEqual(EventDates.calendar.component(.month, from: french.end), 6)
        let german = try XCTUnwrap(EventDates.span("3. März 2027"))
        XCTAssertEqual(EventDates.calendar.component(.month, from: german.start), 3)
        let juillet = try XCTUnwrap(EventDates.span("12 juillet 2027"))
        XCTAssertEqual(EventDates.calendar.component(.month, from: juillet.start), 7)
        XCTAssertNil(EventDates.span("Timetable from HEKS"))
    }

    func testDateFilters() {
        let today = event("t", when: "08 Dec 2026 · 18:00")
        let soon = event("s", when: "12 Dec 2026 · 18:00")
        let later = event("l", when: "20 Jan 2027 · 18:00")
        let long = event("long", when: "01 Dec 2026 – 31 Dec 2026 · open")
        let recurring = event("r")
        let all = [today, soon, later, long, recurring]
        func ids(_ f: EventDateFilter) -> [String] {
            guard let r = f.range(now: now) else { return all.map(\.id) }
            return all.filter { EventDates.isOn($0, from: r.from, to: r.to) }.map(\.id)
        }
        XCTAssertEqual(ids(.any), ["t", "s", "l", "long", "r"])
        XCTAssertEqual(ids(.today), ["t", "long", "r"])
        XCTAssertEqual(ids(.week), ["t", "s", "long", "r"])
        XCTAssertEqual(ids(.month), ["t", "s", "long", "r"])
    }

    func testTheCurrentYearIsLeftOutOfTheShortDate() {
        XCTAssertEqual(EventDates.short("21 Nov 2026 · 13:00", now: now), "21 Nov · 13:00")
        XCTAssertEqual(EventDates.short("05 Dec 2025 – 31 Dec 2026 · x", now: now), "05 Dec 2025 – 31 Dec 2026 · x")
        XCTAssertEqual(EventDates.short("Tuesdays", now: now), "Tuesdays")
    }

    func testVenuesGroupEventsAtOnePointAndSortThem() {
        let a = event("a", through: "2026-12-20T23:59:59+01:00", lat: 47.0, lon: 8.0)
        let b = event("b", through: "2026-12-10T23:59:59+01:00", lat: 47.0, lon: 8.0)
        let c = event("c", lat: 47.008, lon: 8.008)
        let box = GeoBox(west: 7.99, south: 46.99, east: 8.01, north: 47.01)
        let venues = EventsStore.venues(of: [a, b, c], in: box, zoom: 16)
        XCTAssertEqual(venues.count, 2)
        let pin = venues.first { $0.events.count == 2 }
        XCTAssertEqual(pin?.events.map(\.id), ["b", "a"]) // soonest end first
    }

    func testCloseVenuesYieldToTheOneWithSupportProgrammes() {
        let plain = event("plain", cat: .community, tags: ["community"], lat: 47.0, lon: 8.0)
        let support = event("support", tags: ["newcomers"], lat: 47.00001, lon: 8.00001)
        let box = GeoBox(west: 7.99, south: 46.99, east: 8.01, north: 47.01)
        let venues = EventsStore.venues(of: [plain, support], in: box, zoom: 16)
        XCTAssertEqual(venues.map(\.first.id), ["support"])
        // at the closest zoom the neighbour is folded into the shown card
        let folded = EventsStore.venues(of: [plain, support], in: box, zoom: 20.5)
        XCTAssertEqual(folded.count, 1)
        XCTAssertEqual(Set(folded[0].events.map(\.id)), ["plain", "support"])
    }

    func testOnlyEventsInsideTheBoxAreVenues() {
        let inside = event("in", lat: 47.0, lon: 8.0)
        let outside = event("out", lat: 48.0, lon: 9.0)
        let box = GeoBox(west: 7.99, south: 46.99, east: 8.01, north: 47.01)
        XCTAssertEqual(EventsStore.venues(of: [inside, outside], in: box, zoom: 15).map(\.id), ["8.0,47.0"])
    }

    func testBundledJSONFileMatchesTheModel() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Santiago/Resources/Data/Events/community-events.json")
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("data file not found next to the sources") }
        let events = EventsStore.parse(data)
        XCTAssertGreaterThan(events.count, 1000)
        XCTAssertTrue(events
            .allSatisfy {
                !$0.id.isEmpty && !$0.title.isEmpty && (45 ... 48).contains($0.lat) && (5 ... 11).contains($0.lon)
            })
        XCTAssertEqual(Set(events.map(\.id)).count, events.count)
    }
}
