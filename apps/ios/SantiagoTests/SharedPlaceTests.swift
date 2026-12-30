// LOGIC_TEST
import XCTest
@testable import Santiago

/// The same shares as apps/web/tests/test_places_storage.mts through the Swift adapter.
final class SharedPlaceTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    typealias Shared = SharedPlace.Shared
    private func t(_ s: String) -> Shared {
        Shared(text: s)
    }
    private func u(_ s: String) -> Shared {
        Shared(url: s)
    }
    private let kh = "Kunsthaus Zürich", hp = "Heimplatz 1, 8001 Zürich"
    private let gm = "https://www.google.com/maps/", mg = "https://maps.google.com/?q=",
                osm = "https://www.openstreetmap.org/",
                osmd = "https://osmand.net/"

    func testPoints() {
        let gPlace = gm + "place/Kunsthaus+Z%C3%BCrich/@47.3705,8.5450,17z/data=!3m1!4b1!4m6!3m5!1s0x47900aa5e2f4e1b5:0x2b0c1e8b8f1d5f36!8m2!3d47.3702!4d8.5486!16s%2Fm%2F02r_3k"
        let aPlace = "https://maps.apple.com/place?address=Heimplatz%201,%208001%20Z%C3%BCrich&coordinate=47.370216%2C8.548619&name=Kunsthaus%20Z%C3%BCrich"
        let table: [(Shared, Double, Double, String?)] = [
            (t("geo:47.3769,8.5417"), 8.5417, 47.3769, nil), (
                t("geo:0,0?q=47.3702,8.5486(\(kh))"),
                8.5486,
                47.3702,
                kh
            ),
            (
                Shared(title: "Zürich HB", url: gm + "place/Z%C3%BCrich+HB/@47.3779,8.5402,17z/data=!3m1"),
                8.5402,
                47.3779,
                "Zürich HB"
            ),
            (t(mg + "46.9480,7.4474"), 7.4474, 46.948, nil), (
                u(osm + "?mlat=46.2044&mlon=6.1432#map=17/46.2044/6.1432"),
                6.1432,
                46.2044,
                nil
            ),
            (t("47°22'36.8\"N 8°32'30.1\"E\nhttps://maps.app.goo.gl/x"), 8.541694, 47.376889, nil), (
                t("Meet me here: 47.0502, 8.3093 at 14:30"),
                8.3093,
                47.0502,
                nil
            ),
            (u(gPlace), 8.5486, 47.3702, kh), (t(gm + "search/?api=1&query=47.3769%2C%208.5417"), 8.5417, 47.3769, nil),
            (
                t(mg + "47.3769,+8.5417"),
                8.5417,
                47.3769,
                nil
            ),
            (t(mg + "loc:47.37,8.54"), 8.54, 47.37, nil), (t(mg + "loc:47.3769+8.5417"), 8.5417, 47.3769, nil), (
                u(aPlace),
                8.548619,
                47.370216,
                kh
            ),
            (u(osmd + "go.html?lat=47.3702&lon=8.5486"), 8.5486, 47.3702, nil), (
                u(osmd + "map?pin=47.37,8.54"),
                8.54,
                47.37,
                nil
            ),
            (u(osm + "#map=17.5/47.3702/8.5486"), 8.5486, 47.3702, nil), (
                t("47°22’36.8”N 8°32’30.1”E"),
                8.541694,
                47.376889,
                nil
            ),
        ]
        for (shared, lon, lat, name) in table {
            guard let p = SharedPlace(shared), let at = p.at else { XCTFail("no point in \(shared)"); continue }
            XCTAssertEqual(at.lon, lon, accuracy: 1e-4, "\(shared)")
            XCTAssertEqual(at.lat, lat, accuracy: 1e-4, "\(shared)")
            if let name { XCTAssertEqual(p.name, name) }
        }
    }

    func testAddressesNamesAndTextToSearchFor() {
        func q(_ s: String, _ name: String? = nil) -> SharedPlace {
            SharedPlace(name: name, q: s)
        }
        func at(_ lat: Double, _ lon: Double, _ name: String? = nil) -> SharedPlace {
            SharedPlace(
                at: LatLon(lat: lat, lon: lon),
                name: name
            )
        }
        let b3 = "Bundesplatz 3 Bern"
        let table: [(Shared, SharedPlace?)] = [
            (t("geo:0,0?q=Heimplatz+1,+8001+Z%C3%BCrich"), q(hp)), (
                t("geo:0,0?z=17&q=Bahnhofstrasse%201%2C%20Z%C3%BCrich"),
                q("Bahnhofstrasse 1, Zürich")
            ),
            (t("\(kh)\n\(hp), Switzerland\nhttps://maps.app.goo.gl/AbCdEf123"), q(hp, kh)), (
                t(gm + "search/?api=1&query=Bundesplatz+3+Bern"),
                q(b3)
            ),
            (t("Bern 14.30, 12.50 CHF"), q("Bern 14.30, 12.50 CHF")), (
                t("Spitalgasse 4, 3011 Bern"),
                q("Spitalgasse 4, 3011 Bern")
            ),
            (t("https://maps.app.goo.gl/AbCdEf123"), nil), (Shared(), nil),
            (t("Bundesplatz 3, 3005 Bern:https://maps.app.goo.gl/x"), q("Bundesplatz 3, 3005 Bern")), (
                t("Meet @14.30, 1204 Genève"),
                q("Meet @14.30, 1204 Genève")
            ),
            (t("Treffpunkt @19.30, 15. Mai, Kramgasse 12, 3011 Bern"), q("Kramgasse 12, 3011 Bern")), (
                t("Bahnhofstrasse 1\n3011 Bern"),
                q("Bahnhofstrasse 1, 3011 Bern")
            ),
            (t("\(kh)\nHeimplatz 1\n8001 Zürich\nSwitzerland"), q(hp, kh)),
            (
                t("Café Bar 1900\nRue du Rhône 42, 1204 Genève\nhttps://maps.app.goo.gl/xyz"),
                q("Rue du Rhône 42, 1204 Genève", "Café Bar 1900")
            ),
            (t("Rue de Carouge 42 bis\n1205 Genève"), q("Rue de Carouge 42 bis, 1205 Genève")), (
                t("Zytglogge"),
                q("Zytglogge")
            ),
            (t("Seestrasse 12-14\n8002 Zürich"), q("Seestrasse 12-14, 8002 Zürich")), (
                t("Café 3 Könige"),
                q("Café 3 Könige")
            ),
            (t("Hauptstrasse 12/14\n4500 Solothurn"), q("Hauptstrasse 12/14, 4500 Solothurn")), (t("geo:0,0"), nil),
            (
                t("Salle communale\n6, Place du Petit-Saconnex\n1209 Genève"),
                q("Place du Petit-Saconnex 6, 1209 Genève", "Salle communale")
            ),
            (t("\(kh), \(hp)"), q(hp, kh)), (t("geo:47.3702,8.5486?q=Kunsthaus+Z%C3%BCrich"), at(47.3702, 8.5486, kh)),
            (
                t("geo:47.3702,8.5486?q=\(kh)"),
                at(47.3702, 8.5486, kh)
            ),
            (u("https://maps.apple.com/?address=Bundesplatz%203,%203005%20Bern"), q("Bundesplatz 3, 3005 Bern")), (
                t("Location: geo:47.3769,8.5417?z=17"),
                at(47.3769, 8.5417)
            ),
            (t("location: \(mg)47.3769,8.5417"), at(47.3769, 8.5417)),
            (
                Shared(text: gm + "search/?api=1&query=Bundesplatz+3+Bern", url: "https://maps.app.goo.gl/AbCdEf123"),
                q(b3)
            ),
        ]
        for (shared, want) in table { XCTAssertEqual(SharedPlace(shared), want, "\(shared)") }
    }

    func testNumbersThatAreNoPlace() {
        XCTAssertLessThanOrEqual(SharedPlace(t(String(repeating: "x", count: 500)))?.q?.count ?? 0, 120)
        for s in [
            "https://www.immoscout24.ch/search?q=3,5-Zimmer+Bern",
            "https://example.ch/?q=12,50+CHF",
            "https://example.ch/?q=3.5,4.5-Zimmer+Bern",
            "https://example.ch/?q=12.50,13.20+CHF"
        ] { XCTAssertNil(SharedPlace(t(s))?.at, s) }
    }

    func testALongTextIsReadQuickly() {
        for s in [
            String(repeating: "-", count: 100_000) + "x",
            String(repeating: ", ", count: 50_000) + "Switzerland!"
        ] {
            let shared = t(s)
            XCTAssertLessThan(cpuSeconds { _ = SharedPlace(shared) }, 1.5)
        }
        // a long row of signs that does not end the text
        let row = String(repeating: ";", count: 3999) + "a", link = "https://a.ch/?q=" + String(
            repeating: ";",
            count: 3900
        ) + "a"
        let points = "https://a.ch/" + String(repeating: ".", count: 3900) + "a"
        for shared in [Shared(title: row, text: row, url: link), t(points), u(points)] {
            XCTAssertLessThan(cpuSeconds { _ = SharedPlace(shared) }, 0.2)
        }
    }

    func testTheSignsAtTheEndAreLeftOut() {
        XCTAssertEqual(SharedPlace(t("Bern, ;;–- "))?.q, "Bern")
        XCTAssertEqual(SharedPlace(t("Bern;;, Bar -;"))?.q, "Bern;;, Bar")
        XCTAssertEqual(SharedPlace(t("\(mg)46.948,7.4474?!.."))?.at, LatLon(lat: 46.948, lon: 7.4474))
    }

    func testPublishedPlaceInAMessage() {
        let hash = "#go=share&text=geo%3A47.37%2C8.54"
        XCTAssertEqual(SharedPlace(t(SharedJourney.webApp + hash))?.at, LatLon(lat: 47.37, lon: 8.54))
        XCTAssertNil(SharedPlace(t("https://example.org/" + hash)))
    }

    func testLinksIntoTheApp() {
        XCTAssertNil(SharedPlace.shared(hash: "#settings", search: "?lang=de"))
        XCTAssertNil(SharedPlace.shared(hash: "#go=shared", search: ""))
        XCTAssertNil(SharedPlace.shared(hash: "#go=share2&text=Bern", search: ""))
        XCTAssertEqual(SharedPlace.shared(hash: "#go=share&text=Z%C3%BCrich", search: "?text=Bern")?.text, "Zürich")
        XCTAssertEqual(
            SharedPlace.shared(hash: "#go=share&text=geo%3A47.1%2C8.2", search: ""),
            Shared(text: "geo:47.1,8.2")
        )
        XCTAssertEqual(
            SharedPlace.shared(hash: "", search: "?title=Zytglogge&text=&url=https%3A%2F%2Fexample.ch"),
            Shared(title: "Zytglogge", text: "", url: "https://example.ch")
        )
        XCTAssertEqual(SharedPlace.shared(url: URL(string: "https://example.org/app/?text=Bern+HB")!)?.text, "Bern HB")
        XCTAssertEqual(
            SharedPlace.shared(url: URL(string: "santiago://open#go=share&text=Z%C3%BCrich")!)?.text,
            "Zürich"
        )
    }
}
