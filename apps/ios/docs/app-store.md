# To the App Store

What App Store Connect asks for, and the answers that are true for this app. Check them again when a feature sends
something new.

## Upload a build

1. Open `Santiago.xcodeproj`. Target **Santiago** › *Signing & Capabilities*: *Automatically manage signing* is on, the
   team is set, also on **SantiagoWidgets** and **SantiagoShare**. The first time, Xcode registers with your account what the three need (with the watch app, once it is [switched on](watch.md#switching-it-on), the last two as well):

   | Bundle ID | Capabilities |
   |---|---|
   | `app.omniroute.santiago` | App Groups, Time Sensitive Notifications |
   | `app.omniroute.santiago.widgets` | App Groups |
   | `app.omniroute.santiago.share` | App Groups |
   | `app.omniroute.santiago.watchkitapp` | App Groups, Time Sensitive Notifications |
   | `app.omniroute.santiago.watchkitapp.widgets` | App Groups |

   The group is `group.app.omniroute.santiago` for all of them. Time Sensitive Notifications are for "time to leave" and "get off at the next stop", which must come through a Focus.
2. In App Store Connect: *Apps* › **+** › *New App*, iOS, bundle ID `app.omniroute.santiago`, a SKU of your choice.
3. In Xcode choose *Any iOS Device (arm64)*, then *Product* › *Archive*, then *Distribute App* › *App Store Connect*.
4. Raise `CURRENT_PROJECT_VERSION` in `project.yml` for every upload (`MARKETING_VERSION` for a new version), then
   `scripts/dev.sh gen`.
5. Run `apps/ios/scripts/shaders/check.sh` (exit 0 when every current 3D shader is in the pack with matching options and no stale files; also called by `scripts/dev.sh archive`). If any library is missing or stale, rebuild on GitHub with one dispatch on `native-ios-dev` — it compiles both `iphoneos` and `iphonesimulator` packs for iOS 26.0, commits the new pack back to the branch, and uploads it as an artifact:
   `gh workflow run iOS --ref native-ios-dev -f only=shaders` (`apps/ios/scripts/shaders/README.md`).

6. Run `apps/ios/scripts/dev.sh starts`: it builds the app like the release (optimised) for the simulator, starts it five times in Bern with Home and Work saved and once in the
   mountains, and exits non-zero if it is gone after 15 seconds. The tests run in a debug build and don't show a fault that only the optimiser makes: on 27 December 2026 the app
   crashed a second after every start in a town, with all tests green.

`scripts/dev.sh archive` builds the same release archive without signing and checks that the privacy manifest, the icon
and the version keys are in it. It warns while the contact is missing ([below](#still-needs-a-person)) or if the testing tools are in it, and fails if the 3D shader pack is missing, corrupt, or out of date.

A mail **ITMS-90683** may come after the upload, about a missing `NSLocationAlwaysAndWhenInUseUsageDescription`: MapLibre contains the call that asks for "Always", the app
never makes it. As a warning it can be left. Only if the upload is refused for it, add the key to `Santiago/Info.plist` with the text of `NSLocationWhenInUseUsageDescription`.

## Answers

| Question | Answer |
|---|---|
| Category | Navigation (second: Travel) |
| Encryption | Only HTTPS by the system: `ITSAppUsesNonExemptEncryption` is `NO`, so no question at each upload |
| Devices | iPhone, iOS 26 or later; with the watch app, once it is switched on, also Apple Watch, watchOS 26 or later ([watch.md](watch.md)) |
| Sign-in for the review | None: the app has no accounts |
| Background location | While a journey is followed: to say when to get off and to keep the Live Activity right. And with "Track my skiing (riding) speed" switched on (off at first), while you are in or near an area (it begins within 1 km of a run, trail or lift and ends about 2 km from them): to measure your speed with the phone in a pocket. The area's card and Settings › Privacy say so while it goes on, with "Stop measuring". By itself it ends at the latest 3 hours after the last run, or 60 minutes after the app was last opened if that is later; before the first run, moving more than 1 km in the area or climbing starts the 60 minutes again. It does not begin between 23:00 and 6:00 (unless "Measure again" is tapped), nor on board while a journey is followed |
| Content rights | "Yes, it contains third-party content, and I have the rights": timetable, map and places are open data, credited in Settings › Acknowledgements; photos of places come from Wikimedia, a few from another website that OpenStreetMap names. Events are name, date, place and a short description with a link to the organiser; the organisers' pictures are left out, as nobody has permitted them yet ([below](#pictures-of-events)) |
| Advertising identifier, tracking | None |
| Age rating | No to violence, gambling, medical content, chat, advertising and user-generated content. *Unrestricted web access*: no, links open in Safari. *Shared Location* (asked since November 2026: "sharing of real-world location with another person or group"): yes, as a shared journey names its exact start, which can be where you stand. It is one journey, not a live position. In Brazil this gives A16 |
| EU trader (Digital Services Act) | To be declared in *Business* before the first submission, also without the EU among the countries. Whoever publishes must judge it: a trader's address, phone number and e-mail are verified by Apple and shown on the App Store page in the EU |
| iPhone app on Mac and Vision Pro | Switch both off (*Pricing and Availability*): they are on at first, and following a trip, AR and the Lock Screen are made for and tested on an iPhone only |
| Screenshots | One to ten for each language, PNG or JPEG without transparency, from a large iPhone (1320 × 2868); the smaller sizes are made from them. `dev.sh shot` takes them at the size of its simulator, an iPhone 17 Pro: for the large size run the app on a Pro Max. Not with the map of a place still loading, and none with a picture we may not use. The watch app, once it is switched on, needs its own, at least one: 416 × 496 (46 mm), as `scripts/watch.sh shot` takes them |

### App Privacy

Matches `Santiago/PrivacyInfo.xcprivacy`. None of it is linked to a person or used for tracking; the app has no accounts,
no analytics and no advertising.

| Data | Why it is named | Purpose |
|---|---|---|
| Precise location | Start, end and position go to our server to plan and follow a trip; nothing is kept there. Where our server has no answer, Photon gets the middle of the map (to about 100 m) or a tapped point (to about 1 m). swisstopo gets the map's tiles, and with Hiking the view and a hike's path | App functionality |
| Search history | What is typed goes to our server, and where that has no answer to Photon and swisstopo; with Hiking the search for hikes goes to swisstopo. The history itself stays on the iPhone | App functionality |

transport.opendata.ch gets the stations and times of a journey that is opened, and which train where ours does not know its coaches or how full it is: a trip, not a position. Every host with what it
gets: [settings.md](settings.md#privacy).

A **privacy policy URL** is required. The text of Settings › Privacy can serve as the page.

## Pictures of events

The web app's events have 185 pictures from the organisers' websites, without a recorded permission. The app shows one only when its host is in `PERMITTED_PICTURES`
(`scripts/build-events-json.mjs`), which is empty; run the script after adding one. To ask, by host and number of pictures: kob.ch 82, plusport.ch 46, begh.ch 21,
milchjugend.ch 19, bfsug.ch 5, frauentreffkaribu.ch 3, sbv-fsa.ch 3, and one each: aarau.emk-schweiz.ch, chur-kultur.ch (held at d37dhr5745n0y2.cloudfront.net), crocerossaticino.ch, eren.ch, espacefemmes.org, pll-sprachschule.ch.

## Still needs a person

- **Name, e-mail and support page** of who is responsible, in `Santiago/Settings/Model/AppContact.swift`: they then show in Settings › About and Settings › Privacy, and people can write.
  Somebody must read that mail.
- The privacy policy URL and a support URL (the same page as in `AppContact`).
- Trader or not (above), and the permission for the events' pictures if they are to come back.
- The name "Santiago" may be taken in the App Store: have a second one ready ("Santiago: Swiss transport").
- A recording from a real iPhone of the four things below, as the reviewer is not in Switzerland; put its link into the notes.

## Review notes

To be pasted into *App Review Information* › *Notes*, with the link filled in:

```
Santiago plans and follows journeys by public transport in Switzerland. No account is needed. The timetable covers Switzerland only, so please use these places, wherever you are.
Screen recording from a real iPhone: <link>

1. Plan a journey. The first start opens with a short tour: swipe through it, or tap "Skip" at any time. It ends with the location: tap "Continue" and allow it (you may also decline). Tap "Where to?", type "Zürich HB", tap the first result, then "Directions". Tap "Your location" at the top of the journeys and choose "Bern".

2. Background location and Live Activity. Tap the first journey, then "Start". The trip is now followed and the Live Activity appears on the Lock Screen and in the Dynamic Island. The app asks for notifications: they say when to get off.
Why in the background: the phone is in a pocket while people walk and ride. The position tells which step of the trip they are on, when to get off, and that they missed a ride. The blue indicator is on. It ends with "End", ten minutes after arriving, or half an hour after the trip's end. The app asks for "While Using the App" only.

3. AR camera. Tap the menu button at the top left, then "AR camera". If the add-on's page opens instead, switch it on ("+"), close Settings and choose "AR camera" in the menu again. The camera reads signs and vehicle displays of Swiss stops and points to your ride. The picture is processed on the iPhone and never sent. It does not run in the background.

4. Speed tracking on ski runs and bike trails (off at first). Menu > "Add-ons" > "Ski areas" > "+", then switch on "Track my skiing speed". It begins only within 1 km of a run or lift in Switzerland, so it cannot be started elsewhere: see the recording.
Why in the background: people ski with the phone locked in a pocket. While it measures, the blue indicator is on, and the area's card and Settings > Privacy show it with "Stop measuring". It ends about 2 km from the area, and at the latest 3 hours after the last run, or 60 minutes after the app was last opened if that is later.
```
