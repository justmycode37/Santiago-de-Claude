import SwiftUI

/// Settings › Privacy: what stays on the iPhone, what the server gets, what a shared journey keeps, and every other host.
/// The base is the web app's notice (index.html #privacyPage); what differs here is written for this app.
struct PrivacyScreen: View {
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(Outdoors.self) private var outdoors: Outdoors?

    var body: some View {
        GroupedList {
            if let app, let outdoors {
                let measuring = [outdoors.ski, outdoors.bike].filter { $0.saysItMeasures(app.location) }
                if !measuring.isEmpty {
                    Section { ForEach(measuring, id: \.sport) { SportMeasuringRow(store: $0).padding(.vertical, 2) } }
                }
            }
            Section {
                paragraph(
                    "There is no account, no advertising and no analytics. Your iPhone works out much by itself, but the app has to send some things over the internet. This page lists all of them."
                )
            }
            if AppContact.ours.isReachable { responsible(.ours) }
            Section {
                paragraph(
                    "Your position and the addresses you plan with. This iPhone has the timetable and works out by itself: journeys from where you are, or from or to an address or a saved place, walks, when to leave for Home and Work, the last way home, how long it takes to the places in Explore, another way when you miss a train, and which vehicle you are on."
                )
                paragraph(
                    "Your settings and language. When you plan between two stops, the walking and accessibility settings are also sent, as listed below."
                )
                paragraph("Home, Work, the places you star, and the ones you pin on the Now page.")
                paragraph("Your search history. You can switch it off or clear it in Settings.")
                paragraph(
                    "The last place you were at, to about 10 metres, so that the map opens there. It goes when you turn off location for the app."
                )
                paragraph(
                    "The journeys and departures near you that the Now page last showed, and where you were then, until you clear your search history, turn off location for the app, or open it more than 12 hours later."
                )
                paragraph(
                    "The measurements behind “Adjust to how I walk”, while it is on. The walking speed they set is sent like any walking speed."
                )
                paragraph(
                    "The trips kept for fare suggestions, while Trip history is on, and the travel profile you enter with them."
                )
                paragraph("Journeys you save, and what an add-on keeps.")
                paragraph(
                    "Your reminders, and the journey you follow on the Lock Screen and in the Dynamic Island. This iPhone makes them itself, without a push service."
                )
                paragraph(
                    "What widgets, Siri, Spotlight and the app’s icon show: the names of your places, the last stop you opened and its departures, the journeys you saved or follow, and when to leave for Home and Work as the Now page last had it. A place you share with the app is used for 15 minutes, and deleted when you next open the app."
                )
                if WatchLink.isShipped {
                    paragraph(
                        "If you use Santiago on your Apple Watch, it gets your saved places and where they are, your journeys, your starred stops, the stop you opened last and your travel settings, directly from this iPhone. What you remove here is removed there too."
                    )
                }
                paragraph(
                    "The camera’s picture and what AR and Scan read in it. Signs and displays are compared on this iPhone with the stops that come with the app."
                )
                paragraph(
                    "How the map in 3D ran the last time, and what iOS notes when the app closes unexpectedly. Both are in Settings, and leave this iPhone only if you copy or share them."
                )
                paragraph(
                    "In test versions of the app, the recordings under “Ride recording”: the exact way you travelled while the app was open or you followed a journey. In TestFlight’s versions this is on until you turn it off there. After 7 days a recording is deleted the next time you open the app. It leaves this iPhone only if you share it."
                )
            } header: { Text("Stays on this iPhone") } footer: { Text("Deleting the app removes all of it.") }
            Section {
                paragraph(
                    "Search, journeys between two stops, delays and departures come from our own server, \(PrivacyNotice.server). It is reached through Tailscale, which passes the requests on and cannot read them. Your position is not sent to it. The server gets:"
                )
                paragraph(
                    "What you type in the search, as you type it. If you look for a kind of place on a map you have moved yourself, while the app does not know where you are, also the middle of that map."
                )
                paragraph(
                    "When you plan between two stops that you picked in the search: these stops, those on the way and the time. While such a journey is shown or followed, also its trains, for their delays. While the app is open, also the trains of such a journey you have set a reminder for, if this iPhone cannot work out their delays itself."
                )
                paragraph(
                    "With such a plan, the settings it is made with: walking speed, stairs, escalators and wheelchair access, hills, extra change time, the longest walk and the transport types."
                )
                paragraph(
                    "The part of the map you are looking at, for the live vehicles, but only if you have moved the map yourself, no journey is chosen and the app does not know where you are. Otherwise this iPhone works out itself where the vehicles are."
                )
                paragraph(
                    "The stops whose departures you open, the vehicles you tap, and the trains of a journey you open, for the order of their coaches."
                )
                paragraph(
                    "While the app is open, it loads the timetable, the delays, the lines and where the stairs are for all Switzerland: the same files for everybody. Of the map of footpaths itself it loads only the parts for journeys between two stops that you picked, in squares 1 to 8 km wide. They stay on this iPhone until iOS needs the space or the app is deleted."
                )
                paragraph(
                    "From the camera, only which departures to show: the stop that Scan recognised."
                )
                paragraph(
                    "For the widgets, also while the app is closed: the stop of a departures widget, and the trains of the journeys that “Next trip” shows. Also the stop you ask Siri about. Your position is not sent with them."
                )
                if WatchLink.isShipped {
                    paragraph(
                        "Santiago on an Apple Watch asks our server itself. While its first page is open: your exact position together with Home and Work, about every minute and a half. When you open the way to a place: your position together with that place. Also the stops whose departures you open or its watch face shows, and the trains of the journey it follows and of your next saved ones, also while the app is closed."
                    )
                }
                paragraph("Your IP address, as every website does.")
            } header: { Text("Sent to our server") } footer: {
                Text("The server stores none of these requests. Tailscale may keep its own records of the connections.")
            }
            Section {
                paragraph(
                    "A shared journey is its link and nothing else: our server keeps nothing of it. The link says where the journey starts and ends, the stops you added on the way, and its rides with their times. Anyone who has the link can see it. Whoever opens it may ask our server for its stops and trains."
                )
                paragraph(
                    "A journey from your location starts in the link at the stop where you get on. On foot all the way, or with a via stop before the first ride, it starts where you stand."
                )
            } header: { Text("Shared journeys") }
            Section {
                ForEach(PrivacyNotice.others, content: row)
            } header: { Text("Sent to others") } footer: {
                Text("Each of these sees your IP address and what is listed.")
            }
            Section {
                ForEach(PrivacyNotice.fallbacks, content: row)
            } header: { Text("Only when our server has no answer") }
            Section {} footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        "A link you open, such as a ticket at sbb.ch, takes you to that website with the journey it is for."
                    )
                    .wholeText()
                    Text(
                        "Your position comes from your iPhone, and only after you allow it there. While you follow a journey it is also read with the screen locked, until you arrive or end it."
                    )
                    .wholeText()
                    Text(
                        "If you switch on speed tracking in the Ski areas or Mountain biking add-on, your position is also read with the screen locked while you are in or near such an area (up to about 2 km). That begins with the app open, or while you follow a journey, but not between 23:00 and 6:00 unless you tap “Measure again”. It ends when you leave the area, when you stop it on the area’s card or here, and otherwise at the latest 3 hours after the last run or trail that was measured, or 60 minutes after you last opened the app if that is later. Before the first one, the 60 minutes start again when you move more than 1 km in the area or climb."
                    )
                    .wholeText()
                }
            }
        }
        .navigationTitle(Text("Privacy"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func responsible(_ contact: AppContact) -> some View {
        Section {
            Text(verbatim: contact.name).wholeText()
            if let mail = contact.mail { Link(destination: mail) { Text(verbatim: contact.email) } }
            if let site = contact.site { Link(destination: site) { Text(verbatim: contact.page) } }
        } header: { Text("Who is responsible") }
    }

    private func paragraph(_ text: LocalizedStringKey) -> some View {
        Text(text).wholeText()
    }

    private func row(_ host: PrivacyHost) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(LocalizedStringKey(host.name)).font(.headline)
            if !host.domains
                .isEmpty
            {
                Text(verbatim: host.domains.joined(separator: "\n")).font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Text(host.gets).font(.subheadline).wholeText()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
