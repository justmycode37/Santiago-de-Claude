import Foundation
import Testing
@testable import Santiago
// LOGIC_TEST

/// Which events show, when they start and when they are over (apps/web/tests/test_extensions.mts, "Events").
struct EventRulesTests {
    private func event(_ id: String, when: String = "Tuesdays", through: String? = nil,
                       tags: [String] = []) -> CommunityEvent
    {
        CommunityEvent(
            id: id,
            cat: .community,
            title: id,
            lat: 47.4,
            lon: 8.5,
            city: "Zürich",
            venue: "Haus",
            when: when,
            through: through,
            cost: "",
            attendance: "",
            about: "",
            audience: "",
            tags: tags,
            url: ""
        )
    }
    private func at(_ s: String) -> Date {
        EventDates.iso(s)!
    }

    @Test func whichEventsShowForTheOptionsTurnedOn() {
        let all = [
            event("wom", tags: ["women", "language"]),
            event("lang", tags: ["language"]),
            event("meal", tags: ["free-food"]),
            event("plain")
        ]
        func seen(_ tags: [String], newcomer: Bool = false) -> String {
            EventFilter.visible(all, tags: tags, newcomer: newcomer).map(\.id).joined(separator: ",")
        }
        #expect(seen(["women"]) == "wom")
        #expect(seen(["newcomers", "language"], newcomer: true) == "wom,lang")
        #expect(seen(["free-food"]) == "meal")
        #expect(seen([]) == "meal,plain")
        #expect(all.filter(EventTopic.language.includes).map(\.id) == ["wom", "lang"])
    }

    @Test func theStartOfAnEvent() {
        #expect(EventDates.start("23 Nov 2026 · 14:00–16:00") == at("2026-11-23T13:00:00Z"))
        #expect(EventDates.start("3 Mar 2027 · 9:30–11:00") == at("2027-03-03T08:30:00Z"))
        for vague in [
            "Tuesdays 18:00–20:00",
            "23 Nov 2026 · 14 - 19 Uhr",
            "31 Feb 2027 · 14:00–16:00",
            "23 Dezember 2026 · 14:00"
        ] {
            #expect(EventDates.start(vague) == nil, "\(vague)")
        }
    }

    @Test(arguments: [
        ("23 Nov 2026 · 14:00–16:00", "2026-11-23T14:59:00Z", false), (
            "23 Nov 2026 · 14:00–16:00",
            "2026-11-23T15:01:00Z",
            true
        ),
        ("23 Nov 2026 · 14:00", "2026-11-23T22:59:00Z", false), ("23 Nov 2026 · 14:00", "2026-11-23T23:01:00Z", true),
        ("23 Nov 2026 · 20:00–01:00", "2026-11-23T23:59:00Z", false), (
            "23 Nov 2026 · 20:00–01:00",
            "2026-11-24T00:01:00Z",
            true
        ),
        ("23 Nov 2026 · 14:00–16:00, then every Monday", "2027-01-01T12:00:00Z", false), (
            "Tuesdays",
            "2026-11-23T23:00:00Z",
            false
        ),
    ])
    func whenAnEventIsOver(when: String, now: String, over: Bool) {
        #expect(event("e", when: when).isOver(at: at(now)) == over)
    }

    @Test func theEndGivenWithTheListingComesFirst() {
        let e = event("dated", through: "2026-11-23T23:59:59+01:00")
        #expect(!e.isOver(at: at("2026-11-23T22:59:00Z")))
        #expect(e.isOver(at: at("2026-11-23T23:00:00Z")))
        #expect(event("ms", through: "2026-11-23T23:00:00.000Z").end == at("2026-11-23T23:00:00Z"))
    }

    @Test func theDateInTheLanguageOfTheApp() {
        let now = at("2026-11-20T12:00:00Z")
        let german = EventDates.text("23 Nov 2026 · 14:00–16:00", locale: Locale(identifier: "de"), now: now)
        #expect(german.hasPrefix("Mo") && german.hasSuffix("· 14:00–16:00") && !german.contains("2026"))
        #expect(!EventDates.text("3 Mar 2027 · 9:30–11:00", locale: Locale(identifier: "en"), now: now)
            .contains("2027"))
        #expect(EventDates.text("3 Nov 2027 · 9:30–11:00", locale: Locale(identifier: "en"), now: now).contains("2027"))
        #expect(EventDates.text("3 Nov 2025 · 9:30–11:00", locale: Locale(identifier: "en"), now: now).contains("2025"))
        #expect(EventDates
            .text("Tuesdays, 09:30–11:30", locale: Locale(identifier: "de"), now: now) == "Tuesdays, 09:30–11:30")
    }

    @Test func theRhythmInTheLanguageOfTheApp() {
        let german = Locale(identifier: "de")
        for (words, day) in [
            ("Tuesdays in even-numbered weeks, 11:30–12:30", "Dienstag"),
            ("Every other Monday 18:00–20:00", "Montag"),
            ("Mon 11:45–13:00 or Wed 12:05–13:15", "Montag 11:45–13:00"),
            ("Mon, Wed & Thu 09:00–12:00", "Montag, Mittwoch"),
            ("Second and fourth Tuesday 18:00–20:00", "Dienstag"),
            ("Tuesdays 14:00–16:00 outside school holidays", "Dienstag 14:00–16:00")
        ] {
            let text = EventPhrases.rhythm(words, locale: german)
            #expect(text.contains(day) && text != words)
        }
        #expect(EventPhrases.rhythm("Tuesdays, 09:30–11:30", locale: Locale(identifier: "fr")) == "Mardi, 09:30–11:30")
        #expect(EventPhrases.rhythm("Mondays 09:00–11:00", locale: Locale(identifier: "en")) == "Mondays 09:00–11:00")
        for own in ["Mi. 17.30-19.00", "Lundi et jeudi de 9h30 à 11h30", "Montag und Mittwoch, 18.30–20.30 Uhr"] {
            #expect(EventPhrases.rhythm(
                own,
                locale: german
            ) == own)
        }
    }

    /// Our own sentences are English; what the organisers wrote is not, but for a name here and there.
    @Test func everySentenceOfOursIsKnown() throws {
        let file = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
            .appending(path: "../Santiago/Resources/Data/Events/community-events.json").standardizedFileURL
        let events = try JSONDecoder().decode([CommunityEvent].self, from: Data(contentsOf: file))
        #expect(events.count > 500)
        let english = #/(?i)\b(the|and|with|of|any|anyone|for|people|women|migrants?|learners?|learning|adults|refugees|newcomers|residents|players|athletes|free|fees?|visit|registration|required|register|contact the|plus|appointments|weekly|times?|timetable|ask|daily|(?:mon|tues|wednes|thurs|fri|satur|sun)days?|wed|thu|tue)\b/#
        for text in Set(events.flatMap { [$0.cost, $0.attendance, $0.audience] }) where text.contains(english) {
            #expect(EventPhrases.known(text) != nil, "\(text)")
        }
        for when in Set(events.filter { $0.firstDay == nil }.map(\.when)) where when.contains(english) {
            #expect(EventPhrases.isKnownRhythm(when), "\(when)")
        }
    }

    @Test func theLinkOpensTheEventInTheWebApp() {
        #expect(event("speak-out-dinner").link?
            .absoluteString == "https://justmycode37.github.io/Santiago-de-Claude/#event/speak-out-dinner")
    }
}
