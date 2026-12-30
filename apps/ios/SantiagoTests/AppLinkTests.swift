// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// What opens the app from outside: every address, the icon's shortcuts, what the widgets and the share sheet hand over.
struct AppLinkTests {
    init() throws {
        try RulesDoor.open()
    }

    private func link(_ s: String) -> AppLink? {
        URL(string: s).flatMap(AppLink.init)
    }

    @Test func theHashesOfTheWeb() {
        let web = SharedJourney.webApp
        for start in ["santiago://open", web, "santiago://"] {
            #expect(link(start + "#go=home") == .go(.home))
            #expect(link(start + "#go=work") == .go(.work))
            #expect(link(start + "#go=departures") == .go(.departures))
            #expect(link(start + "#go=board&id=8507000") == .go(.board("8507000")))
            #expect(link(start + "#go=recent&id=m1abc00") == .go(.recent("m1abc00")))
            #expect(link(start + "#go=share&text=Z%C3%BCrich+HB") == .share(.init(text: "Zürich HB")))
        }
        #expect(link(web + "?title=A&url=https%3A%2F%2Fx.ch") == .share(.init(title: "A", url: "https://x.ch")))
        #expect(link("santiago://open#go=saved&id=m1abc00") == .go(.saved("m1abc00")))
    }

    @Test func whatAsksForNothing() {
        for s in [
            "santiago://open",
            "santiago://open#go=",
            "santiago://open#go=homes",
            "santiago://open#go=home&x=1",
            "santiago://open#go=board&id=850700",
            "santiago://open#go=board&id=85070001",
            "santiago://open#go=recent&id=",
            "santiago://open#go=recent&id=A-B",
            "santiago://open#go=recent&id=12345678901234567",
            "https://example.org/#go=home",
            "https://justmycode37.github.io/other/#go=home",
            "https://user@justmycode37.github.io/Santiago-de-Claude/#go=home",
            "http://justmycode37.github.io/Santiago-de-Claude/#go=home",
            "https://example.org/?text=a",
            "file:///tmp/a.gpx",
            "file:///tmp/a.gpx#go=home"
        ] { #expect(link(s) == nil, "\(s)") }
    }

    @Test func aGeoAddressIsASharedPlace() throws {
        guard case .share(let s)? = link("geo:0,0?q=47.3702,8.5486(Kunsthaus)")
        else { Issue.record("not shared"); return }
        let p = try #require(SharedPlace(s))
        #expect(p.name == "Kunsthaus" && abs((p.at?.lat ?? 0) - 47.3702) < 1e-6)
        guard case .share(let t)? = link("geo:0,0?q=Kramgasse+49,+Bern") else { Issue.record("not shared"); return }
        #expect(SharedPlace(t)?.q == "Kramgasse 49, Bern")
    }

    @Test func aSharedJourneyStaysOne() {
        for s in [
            SharedJourney.webApp + "#r=abc",
            SharedJourney.webApp + "#Jsru3aQDnx5",
            "santiago://open#Jsru3aQDnx5"
        ] {
            #expect(link(s) == .journey(URL(string: s)!))
        }
        #expect(link(SharedJourney.webApp + "#hikes") == .hikes, "the app's own words are none")
        #expect(link("https://example.org/#Jsru3aQDnx5") == nil && link("\(OwnServer.address)/s/Ab3dE6fG9h") == nil)
    }

    /// What the add-ons share: the web's addresses, and the app's own.
    @Test func thePagesOfTheAddons() throws {
        for start in ["santiago://open", SharedJourney.webApp] {
            #expect(link(start + "#event/witikon-language-cafe") == .event("witikon-language-cafe"))
            #expect(link(start + "#event/caf%C3%A9%2F1") == .event("café/1"))
            #expect(link(start + "#hikes") == .hikes)
            #expect(link(start + "#hike/s%3A1234") == .hike("s:1234") && link(start + "#hike/s:1234") ==
                .hike("s:1234"))
            for none in [
                "#event/",
                "#event",
                "#hike/",
                "#hike",
                "#hikes/1",
                "#events/a",
                "#hike/" + String(repeating: "a", count: 201)
            ] { #expect(link(start + none) == nil, "\(none)") }
        }
        #expect(link("https://example.org/#event/a") == nil && link("https://example.org/#hikes") == nil)
        #expect(AppLink.event("a").addon == .events && AppLink.hikes.addon == .hiking && AppLink.hike("s:1")
            .addon == .hiking && AppLink.go(.home).addon == nil)
        #expect(!AppLink.event("a").needsPosition(hasHome: true, hasWork: true) && !AppLink.hikes.needsPosition(
            hasHome: true,
            hasWork: true
        ))
    }

    @Test func aSkiDay() {
        for start in ["santiago://open", SharedJourney.webApp] {
            #expect(link(start + "#skiday/zermatt") == .skiDay("zermatt", day: nil))
            #expect(link(start + "#skiday/zermatt/2027-01-16") == .skiDay("zermatt", day: "2027-01-16"))
            #expect(link(start + "#skiday/a%2Fb") == .skiDay("a/b", day: nil))
            for none in [
                "#skiday/",
                "#skiday/zermatt/",
                "#skiday/zermatt/soon",
                "#skiday/zermatt/2027-01-16/x",
                "#skiday/" + String(repeating: "a", count: 201)
            ] { #expect(link(start + none) == nil, "\(none)") }
        }
        #expect(link("https://example.org/#skiday/zermatt") == nil)
        #expect(AppLink.skiDay("a", day: nil).addon == .ski && !AppLink.skiDay("a", day: nil).needsPosition(
            hasHome: true,
            hasWork: true
        ))
    }

    @Test func thePagesOfTheSettings() {
        for start in ["santiago://open", SharedJourney.webApp] {
            #expect(link(start + "#settings/language") == .settings(.language) && link(start + "#settings/addons") ==
                .settings(.addons))
            for first in ["#settings", "#settings/", "#settings/else", "#settings/language/x"] { #expect(
                link(start + first) == .settings(.first),
                "\(first)"
            ) }
            #expect(link(start + "#set") == nil)
        }
        #expect(AppLink.settings(.first).addon == nil && !AppLink.settings(.first).needsPosition(
            hasHome: true,
            hasWork: true
        ))
    }

    @Test func everyLinkIsReadAsItWasWritten() {
        for l in [
            OutsideLink.home,
            .work,
            .departures,
            .board("8503000"),
            .recent("abc12"),
            .saved("m1abc00"),
            .journey(OutsideJourney.followed),
            .journey(UUID().uuidString),
            .search(""),
            .search("Zürich HB & Café +1 #7")
        ] {
            #expect(AppLink(l.url) == .go(l), "\(l.url)")
        }
        for bad in [
            "#go=journey",
            "#go=journey&id=",
            "#go=journey&id=a b",
            "#go=journey&id=" + String(repeating: "a", count: 41)
        ] { #expect(OutsideLink(hash: bad) == nil, "\(bad)") }
        #expect(OutsideLink(hash: OutsideLink.search(String(repeating: "a", count: 500)).hash) == .search(String(
            repeating: "a",
            count: 120
        )))
    }

    @Test func whatWaitsForThePosition() {
        func needs(_ l: AppLink, home: Bool = true) -> Bool {
            l.needsPosition(hasHome: home, hasWork: false)
        }
        #expect(needs(.go(.home)) && !needs(.go(.home), home: false) && !needs(.go(.work)))
        #expect(needs(.go(.departures)) && needs(.go(.saved("a"))) && !needs(.go(.board("8507000"))) &&
            !needs(.go(.journey("a"))) && !needs(.go(.search("a"))))
        #expect(needs(.share(.init(text: "geo:47.37,8.54"))) && !needs(.share(.init(text: "Kramgasse 49, Bern"))))
    }

    // MARK: The icon

    private func place(_ r: OutsidePlace.Role) -> OutsidePlace {
        OutsidePlace(
            id: r.rawValue,
            role: r,
            title: r.rawValue,
            detail: "",
            symbol: "star"
        )
    }
    private let recent = [RecentShortcut(id: "a", label: "Bern → Thun"), RecentShortcut(id: "b", label: "Zoo")]

    @Test func theIconHasRoomForFour() {
        func links(_ p: [OutsidePlace], _ r: [RecentShortcut]) -> [OutsideLink] {
            IconShortcut.list(
                places: p,
                recent: r,
                words: .own
            ).map(\.link)
        }
        #expect(links([], []) == [.home, .work, .departures])
        #expect(links([], Array(recent.prefix(1))) == [.home, .work, .departures, .recent("a")])
        #expect(links([], recent) == [.home, .departures, .recent("a"), .recent("b")], "Work is not set: it makes room")
        #expect(links([place(.work)], recent) == [.work, .departures, .recent("a"), .recent("b")])
        #expect(
            links([place(.home), place(.work)], recent) == [.home, .work, .departures, .recent("a")],
            "iOS shows no fifth"
        )
    }

    // MARK: What is handed over

    private func store() -> OutsideStore {
        let name = "outside-tests-\(UUID().uuidString)"
        return OutsideStore(defaults: UserDefaults(suiteName: name)!)
    }

    @Test func aSharedPlaceWaitsOnceAndNotForLong() {
        let s = store(), t = Date(timeIntervalSince1970: 1_800_000_000), w = SharedWaiting(
            title: "A",
            text: "Bern",
            url: nil,
            at: t
        )
        s.wait(w)
        #expect(s.takeWaiting(now: t.addingTimeInterval(600)) == w)
        #expect(s.takeWaiting(now: t.addingTimeInterval(600)) == nil)
        s.wait(w)
        #expect(s.takeWaiting(now: t.addingTimeInterval(OutsideStore.waitsS + 1)) == nil)
    }

    @Test func theStateIsToldOnce() {
        let s = store()
        #expect(s.told == nil && s.state == .none)
        var state = OutsideState.none
        state.places = [place(.home)]
        #expect(s.tell(state) && !s.tell(state) && s.state == state)
        s.remember(OutsideStop(uic: "8507000", name: "Bern"))
        #expect(s.lastStop?.name == "Bern")
    }

    /// After an update the widgets run before the app has written its new words: what an earlier version wrote still counts.
    @Test func anOlderStateIsStillRead() throws {
        let s = store()
        var state = OutsideState.none
        (state.places, state.words.home, state.share.done, state.isRightToLeft) = (
            [place(.home)],
            "Zuhause",
            "Fertig",
            true
        )
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        #expect(json["engine"] == nil)
        json["engine"] = "https://old.invalid"
        var words = try #require(json["words"] as? [String: String]),
            share = try #require(json["share"] as? [String: String])
        words["gone"] = nil; words["refresh"] = nil; words["aWordOfOld"] = "x"; share["reading"] = nil
        (json["words"], json["share"], json["isRightToLeft"]) = (words, share, nil)
        s.defaults.set(try JSONSerialization.data(withJSONObject: json), forKey: "outside.state.v1")
        let told = try #require(s.told)
        #expect(told.words.home == "Zuhause" && told.words.gone == OutsideWords.own.gone && told.words
            .refresh == OutsideWords.own.refresh)
        #expect(told.share.done == "Fertig" && told.share.reading == ShareWords.own.reading)
        #expect(told.places == state.places && !told.isRightToLeft)
        // (without any words at all)
        s.defaults.set(
            try JSONSerialization.data(withJSONObject: ["places": json["places"]!]),
            forKey: "outside.state.v1"
        )
        #expect(s.told?.places == state.places && s.told?.words == .own)
    }

    @Test func theStopsAreForgotten() {
        let s = store()
        s.remember(OutsideStop(uic: "8507000", name: "Bern"))
        s.keep(KeptBoard(tried: .now), of: "8507000")
        #expect(s.widgetStops.map(\.uic) == ["8507000"])
        s.tell(.none)
        s.forgetStops()
        #expect(s.lastStop == nil && s.board(of: "8507000") == nil && s.told != nil)
    }

    /// Two widgets write in two processes: none may write back what it read of the others.
    @Test nonisolated func twoWidgetsAtOnceLoseNoBoard() {
        for _ in 0 ..< 20 {
            let s = OutsideStore(defaults: UserDefaults(suiteName: "outside-tests-\(UUID().uuidString)")!), uics = [
                "8507000",
                "8507100",
                "8503000"
            ]
            s.defaults.set(Data("{}".utf8), forKey: "outside.boards.v1") // (all in one, as the first builds had them)
            DispatchQueue.concurrentPerform(iterations: uics.count) { s.keep(KeptBoard(tried: .now), of: uics[$0]) }
            #expect(uics.allSatisfy { s.board(of: $0) != nil } && s.defaults.object(forKey: "outside.boards.v1") == nil)
        }
    }

    @Test func onlyTheNewestBoardsAreKept() {
        let s = store(), t = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0 ..< 9 { s.keep(KeptBoard(tried: t.addingTimeInterval(Double(i))), of: "\(8_507_000 + i)") }
        #expect(s.board(of: "8507002") == nil && s.board(of: "8507003") != nil && s.board(of: "8507008") != nil)
    }
}
