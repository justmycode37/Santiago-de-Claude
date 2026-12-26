import SwiftUI

/// Settings › Privacy: what stays on the iPhone, what the server gets, what a shared journey keeps, and every other host.
/// The base is the web app's notice (index.html #privacyPage); what differs here is written for this app.
struct PrivacyScreen: View {
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(Outdoors.self) private var outdoors: Outdoors?

    var body: some View {
        SetPage(Text("Privacy")) {
            if let app, let outdoors {
                let measuring = [outdoors.ski, outdoors.bike].filter { $0.saysItMeasures(app.location) }
                if !measuring.isEmpty {
                    SetProse { ForEach(measuring, id: \.sport) { SportMeasuringRow(store: $0) } }.padding(.bottom, 16)
                }
            }
            SetProse {
                paragraph("There is no account, no advertising and no analytics. To plan a journey the app has to send some things over the internet. This page lists all of them.")
            }
            if AppContact.ours.isReachable { responsible(.ours) }
            SetHead(Text("Stays on this iPhone"))
            SetProse {
                paragraph("Your settings and language. The walking and accessibility settings are also sent with every journey request, as listed below.")
                paragraph("Home, Work and the places you star.")
                paragraph("Your search history. You can switch it off or clear it in Settings.")
                paragraph("The last place you were at, to about 10 metres, so that the map opens there. It goes when you turn off location for the app.")
                paragraph("The measurements behind “Adjust to how I walk”, while it is on. The walking speed they set is sent like any walking speed.")
                paragraph("The trips kept for fare suggestions, while Trip history is on, and the travel profile you enter with them.")
                paragraph("Journeys you save, and what an add-on keeps.")
                paragraph("Your reminders, and the journey you follow on the Lock Screen and in the Dynamic Island. This iPhone makes them itself, without a push service.")
                paragraph("What widgets, Siri, Spotlight and the app’s icon show: the names of your places, the last stop you opened and its departures. A place you share with the app is used for 15 minutes, and deleted when you next open the app.")
                paragraph("The camera’s picture and what AR and Scan read in it. Signs and displays are compared on this iPhone with the stops that come with the app.")
            }
            SetFoot(Text("Deleting the app removes all of it."))
            SetHead(Text("Sent to our server"))
            SetProse {
                paragraph("Journeys, walks, search and live vehicles come from our own server, \(PrivacyNotice.server). It is reached through Cloudflare, which carries the requests. The server gets:")
                paragraph("What you type in the search, with your position or the middle of the map so that places near you come first. This happens without planning a journey.")
                paragraph("The start and end of every journey and walk, exactly. When the start is your location, that is your GPS position.")
                paragraph("Between 17:00 and 4:00, while the app is open and Home is set: your exact position together with Home, about every ten minutes, and every minute when the last way home is near. On the page of a journey that arrives in the evening, also the place it goes to together with Home.")
                paragraph("With every journey request, the settings it is planned with: walking speed, stairs, escalators and wheelchair access, hills, extra change time, the longest walk and the transport types.")
                paragraph("While you follow a journey: your exact position again when you leave the walking route.")
                paragraph("To tell which vehicle you are on, your exact position: when you tap “Already on board?”, and while you follow a journey and seem to be on another vehicle than the planned one.")
                paragraph("The part of the map you are looking at, for the live vehicles.")
                paragraph("The stops whose departures you see: those nearest to you, every 30 seconds while the start page shows them, and the ones you open. Also the vehicles and trains you follow or look at. While the app is open, also the trains of a journey you have set a reminder for.")
                paragraph("From the camera, only which departures to show: the stop Scan recognised, the stop where you board and where you get off, and on board the trip you are on.")
                paragraph("The stop of a departures widget, also while the app is closed, and the stop you ask Siri about. Your position is not sent with it.")
                paragraph("A point you tap to drop a pin or to set Home or Work, to find its address.")
                paragraph("Your IP address, as every website does.")
            }
            SetFoot(Text("The server stores none of these requests. Cloudflare may keep its own records."))
            SetHead(Text("Shared journeys"))
            SetProse {
                paragraph("When you share a journey, our server keeps it for 400 days so that the link works: its start and end with their names and exact positions, the stops you added on the way, its times and rides, and of your settings the walking speed, longest walk, extra change time and transport types. Your accessibility settings are not part of it. Anyone who has the link can see it.")
                paragraph("If you shared from your location, the start is where you stood. Tapping Share saves it, also when you then cancel.")
                paragraph("To limit misuse, the server remembers for an hour, in memory only, which IP addresses shared a journey.")
                if AppContact.ours.isReachable { paragraph("Send us the link and we delete the journey.") }
            }
            SetHead(Text("Sent to others"))
            SetProse {
                ForEach(PrivacyNotice.others, content: row)
            }
            SetFoot(Text("Each of these sees your IP address and what is listed."))
            SetHead(Text("Only when our server has no answer"))
            SetProse {
                ForEach(PrivacyNotice.fallbacks, content: row)
            }
            SetFoot("A link you open, such as a ticket at sbb.ch, takes you to that website with the journey it is for.")
            SetFoot("Your position comes from your iPhone, and only after you allow it there. While you follow a journey it is also read with the screen locked, until you arrive or end it.")
            SetFoot("If you switch on speed tracking in the Ski areas or Mountain biking add-on, your position is also read with the screen locked while you are in or near such an area (up to about 2 km). That begins with the app open, or while you follow a journey, but not between 23:00 and 6:00 unless you tap “Measure again”. It ends when you leave the area, when you stop it on the area’s card or here, and otherwise at the latest 3 hours after the last run or trail that was measured, or 60 minutes after you last opened the app if that is later. Before the first one, the 60 minutes start again when you move more than 1 km in the area or climb.")
        }
    }

    @ViewBuilder private func responsible(_ contact: AppContact) -> some View {
        SetHead("Who is responsible")
        SetProse {
            Text(verbatim: contact.name)
            if let mail = contact.mail { Link(destination: mail) { Text(verbatim: contact.email) } }
            if let site = contact.site { Link(destination: site) { Text(verbatim: contact.page) } }
        }
        .tint(Palette.accentInk)
    }

    private func paragraph(_ text: LocalizedStringKey) -> some View { Text(text) }

    private func row(_ host: PrivacyHost) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(LocalizedStringKey(host.name)).type(17, line: 21.25)
            if !host.domains.isEmpty { Text(verbatim: host.domains.joined(separator: "\n")).type(13, line: 17.55).foregroundStyle(Palette.barSecondary) }
            Text(host.gets)
        }
        .accessibilityElement(children: .combine)
    }
}
