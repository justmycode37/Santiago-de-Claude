# To the App Store

What App Store Connect asks for, and the answers that are true for this app. Check them again when a feature sends
something new.

## Upload a build

1. Open `Santiago.xcodeproj`. Target **Santiago** › *Signing & Capabilities*: *Automatically manage signing* is on, the
   team is set. The first time, Xcode registers the bundle ID `app.omniroute.santiago` with your account.
2. In App Store Connect: *Apps* › **+** › *New App*, iOS, bundle ID `app.omniroute.santiago`, a SKU of your choice.
3. In Xcode choose *Any iOS Device (arm64)*, then *Product* › *Archive*, then *Distribute App* › *App Store Connect*.
4. Raise `CURRENT_PROJECT_VERSION` in `project.yml` for every upload (`MARKETING_VERSION` for a new version), then
   `scripts/dev.sh gen`.

`scripts/dev.sh archive` builds the same release archive without signing and checks that the privacy manifest, the icon
and the version keys are in it.

## Answers

| Question | Answer |
|---|---|
| Category | Navigation (second: Travel) |
| Encryption | Only HTTPS by the system: `ITSAppUsesNonExemptEncryption` is `NO`, so no question at each upload |
| Devices | iPhone, iOS 26 or later |
| Sign-in for the review | None: the app has no accounts |
| Background location | While a journey is followed: to say when to get off and to keep the Live Activity right. And with "Track my skiing (riding) speed" switched on (off at first), while you are in or near an area (it begins within 1 km of a run, trail or lift and ends about 2 km from them): to measure your speed with the phone in a pocket. The area's card and Settings › Privacy say so while it goes on, with "Stop measuring". By itself it ends at the latest 3 hours after the last run, or 60 minutes after the app was last opened if that is later; before the first run, moving more than 1 km in the area or climbing starts the 60 minutes again. It does not begin between 23:00 and 6:00 (unless "Measure again" is tapped), nor on board while a journey is followed |
| Content rights | "Yes, it contains third-party content, and I have the rights": timetable, map and places are open data, credited in Settings › Acknowledgements; photos of places come from Wikimedia, a few from another website that OpenStreetMap names. Events are name, date, place and a short description with a link to the organiser; the organisers' pictures are left out, as nobody has permitted them yet ([below](#pictures-of-events)) |
| Advertising identifier, tracking | None |

### App Privacy

Matches `Santiago/PrivacyInfo.xcprivacy`. None of it is linked to a person or used for tracking; the app has no accounts,
no analytics and no advertising.

| Data | Why it is named | Purpose |
|---|---|---|
| Precise location | Start, end and position go to our server to plan and follow a trip; a shared journey is kept there for 400 days. Where our server has no answer, Photon gets the middle of the map (to about 100 m) or a tapped point (to about 1 m). swisstopo gets the map's tiles, and with Hiking the view and a hike's path | App functionality |
| Search history | What is typed goes to our server, and where that has no answer to Photon and swisstopo; with Hiking the search for hikes goes to swisstopo. The history itself stays on the iPhone | App functionality |

transport.opendata.ch gets the stations and times of a journey that is opened, and which train where ours does not know its coaches or how full it is: a trip, not a position. Every host with what it
gets: [settings.md](settings.md#privacy).

A **privacy policy URL** is required. The text of Settings › Privacy can serve as the page.

## Pictures of events

The web app's events have 185 pictures from the organisers' websites, without a recorded permission. The app shows one only when its host is in `PERMITTED_PICTURES`
(`scripts/build-events-json.mjs`), which is empty; run the script after adding one. To ask, by host and number of pictures: kob.ch 82, plusport.ch 46, begh.ch 21,
milchjugend.ch 19, bfsug.ch 5, frauentreffkaribu.ch 3, sbv-fsa.ch 3, and one each: aarau.emk-schweiz.ch, chur-kultur.ch (held at d37dhr5745n0y2.cloudfront.net), crocerossaticino.ch, eren.ch, espacefemmes.org, pll-sprachschule.ch.

## Still needs a person

- The privacy policy URL and a support URL.
- The name "Santiago" may be taken in the App Store: have a second one ready ("Santiago: Swiss transport").
- A look at the review notes: the timetable covers Switzerland, so tell the reviewer to search "Bern" to "Zürich HB".
