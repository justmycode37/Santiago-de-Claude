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
    /// The team's own server.
    static let server = "kante.omniroute.app"

    /// Asked in the ordinary use of the app.
    static let others: [PrivacyHost] = [
        .init(name: "Apple", domains: [], gets: "Draws the map. It gets the parts of the map you look at, under Apple’s own privacy policy."),
        .init(name: "GitHub", domains: ["justmycode37.github.io"],
              gets: "Hosts the app’s data. Some requests tell where you look or travel: the places around the middle of the map, and the 3D models and photos of stations near your journey."),
        .init(name: "Wikimedia", domains: ["commons.wikimedia.org", "upload.wikimedia.org"],
              gets: "Holds the photos of places and stops. It gets which photos you load. A few places’ photos are on another website that OpenStreetMap names, and that website then gets the same."),
        .init(name: "Opendata.ch", domains: ["transport.opendata.ch"],
              gets: "Gets your boarding station and departure time for how full the train is, where our server does not know."),
        .init(name: "Google Translate", domains: ["translate.googleapis.com"],
              gets: "Only when you choose a language other than English, German, French or Italian: the language, and the app’s own texts, all of them at once. Never a place, a name, an address or what you type: those are filled in on your iPhone."),
    ]

    /// Asked only for what the server does not offer, or cannot answer in time.
    static let fallbacks: [PrivacyHost] = [
        .init(name: "Photon (Komoot)", domains: ["photon.komoot.io"], gets: "What you search and the middle of the map to about 100 m, or a point you tap to about 1 m."),
        .init(name: "swisstopo", domains: ["api3.geo.admin.ch"], gets: "What you search."),
        .init(name: "OpenStreetMap", domains: ["api.openstreetmap.org", "overpass-api.de"], gets: "Which places are in your results, for their opening hours."),
        .init(name: "Wikidata", domains: ["www.wikidata.org"], gets: "Which places are in your results, for their photos."),
    ]

    /// Websites that open only when you tap a link to them.
    static let links = ["www.sbb.ch", "www.openstreetmap.org"]
}

/// Settings › Privacy: what stays on the iPhone, what the server gets, what a shared journey keeps, and every other host.
/// The base is the web app's notice (index.html #privacyPage); what differs here is written for this app.
struct PrivacyScreen: View {
    var body: some View {
        List {
            Section {
                Text("There is no account, no advertising and no analytics. To plan a journey the app has to send some things over the internet. This page lists all of them.")
            }
            Section {
                Text("Your settings and language. The walking and accessibility settings are also sent with every journey request, as listed below.")
                Text("Home, Work and the places you star.")
                Text("Your search history. You can switch it off or clear it in Settings.")
                Text("The measurements behind “Adjust to how I walk”, while it is on. The walking speed they set is sent like any walking speed.")
                Text("The trips kept for fare suggestions, while Trip history is on, and the travel profile you enter with them.")
                Text("Journeys you save, your reminders, and what an add-on keeps.")
                Text("The camera’s picture. AR and Scan read it on this iPhone and send no picture anywhere. They ask our server for the departures of the stops near you, of the stops of your journey and of the stop they recognise.")
            } header: { Text("Stays on this iPhone") } footer: { Text("Deleting the app removes all of it.") }
            Section {
                Text("Journeys, walks, search and live vehicles come from our own server, \(PrivacyNotice.server). It is reached through Cloudflare, which carries the requests. The server gets:")
                Text("What you type in the search, with your position or the middle of the map so that places near you come first. This happens without planning a journey.")
                Text("The start and end of every journey and walk, exactly. When the start is your location, that is your GPS position.")
                Text("With every journey request, the settings it is planned with: walking speed, stairs, escalators and wheelchair access, hills, extra change time, the longest walk and the transport types.")
                Text("While a journey is open: your exact position again when you leave the walking route.")
                Text("To tell which vehicle you are on, your exact position: while you seem to be riding, and when you tap “Already on board?”.")
                Text("The part of the map you are looking at, for the live vehicles.")
                Text("The stops whose departures you open, and the vehicles and trains you follow or look at.")
                Text("A point you tap to drop a pin or to set Home or Work, to find its address.")
                Text("Your IP address, as every website does.")
            } header: { Text("Sent to our server") } footer: { Text("The server stores none of these requests. Cloudflare may keep its own records.") }
            Section {
                Text("When you share a journey, our server keeps it for 400 days so that the link works: its start and end with their names and exact positions, its times and rides, and the walking and accessibility settings it was planned with. Anyone who has the link can see it.")
                Text("If you shared from your location, the start is where you stood. Tapping Share saves it, also when you then cancel.")
                Text("To limit misuse, the server remembers for an hour, in memory only, which IP addresses shared a journey.")
            } header: { Text("Shared journeys") }
            Section {
                ForEach(PrivacyNotice.others, content: row)
            } header: { Text("Sent to others") } footer: { Text("Each of these sees your IP address and what is listed.") }
            Section {
                ForEach(PrivacyNotice.fallbacks, content: row)
            } header: { Text("Only when our server has no answer") }
            Section {} footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("A link you open, such as a ticket at sbb.ch, takes you to that website with the journey it is for.")
                    Text("Your position comes from your iPhone, and only after you allow it there.")
                }
            }
        }
        .font(.subheadline)
        .navigationTitle(Text("Privacy"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ host: PrivacyHost) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: host.name).font(.headline)
            if !host.domains.isEmpty { Text(verbatim: host.domains.joined(separator: "\n")).font(.caption.monospaced()).foregroundStyle(.secondary) }
            Text(host.gets)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
