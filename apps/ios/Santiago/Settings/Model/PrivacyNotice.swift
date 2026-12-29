import SwiftUI

/// Another service the app asks, as the privacy notice names it. SourcesTests holds the notice to the code: a host that is in
/// the Swift sources is here, or in `PrivacyNotice.links`.
struct PrivacyHost: Identifiable {
    let name: String
    let domains: [String]
    let gets: LocalizedStringKey
    var id: String { name }
}

enum PrivacyNotice {
    /// The team's own server, by its name alone.
    static let server = OwnServer.url.host() ?? OwnServer.address

    /// Asked in the ordinary use of the app.
    static let others: [PrivacyHost] = [
        .init(
            name: "Apple",
            domains: [],
            gets: "iOS translates operators’ messages about disruptions on your iPhone itself, without a tap, and the text of an event or of a place when you tap Translate. All of it under Apple’s own privacy policy."
        ),
        .init(name: "GitHub", domains: ["justmycode37.github.io"],
              gets: "Hosts the app’s data. The places on the map are loaded all together, the same for everybody. Some requests tell where you look or travel: the 3D models and photos of stations near your journey, the ski and bike areas you look at, and the pictures of events, the nearest first. Until all places are there, also those around a map that you have moved yourself while the app does not know where you are. For the camera it is also asked for photos to compare with, of the area around you in squares about 2 km wide."),
        .init(name: "Wikimedia", domains: ["commons.wikimedia.org", "upload.wikimedia.org", "thumb.wikimedia.org"],
              gets: "Holds the photos of places and stops, and part of those in Explore, which are loaded as they are shown. It gets which photos you load, and in Explore that tells what is suggested near you. A few places’ photos are on another website that OpenStreetMap names, and that website then gets the same."),
        .init(name: "Opendata.ch", domains: ["transport.opendata.ch"],
              gets: "Gets the stations and times of a journey you open, for its ticket price. Where our server does not know a train’s coaches, it also gets which train you look at and the day; where it does not know how full the train is, your boarding station and departure time."),
        .init(name: "Google Translate", domains: ["translate.googleapis.com"],
              gets: "Only when you choose a language other than English, German, French or Italian: the language, and the app’s own texts, all of them at once. Never a place, a name, an address or what you type: those are filled in on your iPhone."),
        .init(
            name: "swisstopo",
            domains: ["vectortiles.geo.admin.ch", "wmts.geo.admin.ch", "3d.geo.admin.ch", "api3.geo.admin.ch"],
            gets: "Draws the map. It gets the parts you look at, in 3D also for the land, buildings and trees there. For when there is no network it also gets the area up to about 2.5 km around you, and the area along a journey you follow. With the Hiking add-on: the hikes you search for, and the path of a hike you open, one of your own too, for its height profile."
        ),
        .init(
            name: "LiftRadar",
            domains: ["liftradar.eu"],
            gets: "Only while Lift busyness is on: the ski areas you look at, have on your way or see suggested in Explore. The data of those suggested is then loaded from GitHub, too. Without it only the area you tap “Check which lifts are open” for in Ski day."
        ),
        .init(
            name: "Lift companies",
            domains: [],
            gets: "Only when you open a ski area’s piste map: the website of its lift company, or the one that holds its pictures, gets which map you open."
        ),
    ]

    /// Asked only when the server does not answer.
    static let fallbacks: [PrivacyHost] = [
        .init(
            name: "Photon (Komoot)",
            domains: ["photon.komoot.io"],
            gets: "What you search. Only if you have moved the map yourself and the app does not know where you are, also the middle of the map to about 100 m, or a point you tap to about 1 m."
        ),
        .init(name: "swisstopo", domains: ["api3.geo.admin.ch"], gets: "What you search."),
        .init(
            name: "OpenStreetMap",
            domains: ["api.openstreetmap.org"],
            gets: "Which places are in your results, for their opening hours."
        ),
        .init(
            name: "Wikidata",
            domains: ["www.wikidata.org"],
            gets: "Which places are in your results, for their photos."
        ),
    ]

    /// Websites that open only when you tap a link to them, or whoever you share a place with does.
    static let links = [
        "www.sbb.ch", "www.openstreetmap.org", "maps.apple.com", "api.panoramax.xyz", "www.mapillary.com",
        // Settings › Acknowledgements
        "opentransportdata.swiss", "www.swisstopo.admin.ch", "www.geo.admin.ch", "schweizmobil.ch", "opendata.swiss",
        "panoramax.fr",
        "translate.google.com",
        "creativecommons.org", "github.com", "maplibre.org", "www.geocat.ch", "geodienste.ch", "www.bak.admin.ch",
        "www.bav.admin.ch",
        "de.wikipedia.org", "fr.wikipedia.org",
    ]
}
