# How we compare: ZVV app, Transit, Google Maps (public transport only)

Research of 9 December 2026. Our side is what the code does (checked against `src/` and `kante/`, not only the docs). The
other apps' side is from their help pages, store listings, release notes, press and user reviews (sources at the end);
nobody here used them hands-on in Switzerland. **?** means no source said either way. For Google Maps only transit
directions, transit data and station features count.

## At a glance

✅ yes · ◐ partly · ❌ no · ? not found

| | **Ours** | **ZVV** | **Transit** | **Google Maps** |
| --- | --- | --- | --- | --- |
| **Planning** | | | | |
| All of Switzerland | ✅ national GTFS | ✅ | ◐ 14 Swiss regions listed, quality untested | ✅ via opentransportdata.swiss since 2020 |
| Arrive by | ✅ | ? | ✅ | ✅ |
| Via stop | ❌ | ? | ? | ❌ no waypoints in transit |
| Mode filter | ✅ train/tram/bus/boat/cable car | ? | ✅ | ? |
| Walking speed | ✅ 5 presets, or learned from how you walk | ? | ✅ | ? |
| Tight changes (real walk instead of official minimum) | ✅ the engine times the walk between platforms | ❌ leaves out tight "sneaker" changes | ? | ✅ the reason it sometimes beats ZVV/SBB |
| Step-free / wheelchair | ◐ settings exist, OSM gaps, no guarantee | ? | ✅ step-free trips, "accessible first" | ◐ some cities, Switzerland ? |
| Bike, bike-share, scooter, ride-hail with transit | ❌ walk only | ◐ Mobility and PubliBike shown on the map, booked in their apps | ✅ | ◐ where partners exist |
| Cross-border | ❌ | ? | ? | ◐ shows some international trains |
| Free result count | several, Earlier/Later | ✅ | 3 (more with Royale, the paid plan) | ✅ |
| **Live data** | | | | |
| Delays, live platform changes | ✅ the walk moves to the new platform | ✅ | ? in Switzerland | ✅ (reports of wrong platforms) |
| Cancellations | ◐ marked, with Replan | ? | ✅ also "likely cancelled" from its own analysis | ? |
| Network disruptions and service alerts | ❌ only alerts about your own journey | ✅ incident overview for the ZVV area | ✅ per line, subscribable, detours drawn | ✅ |
| Live vehicles on the map | ◐ placed from stop times (Switzerland has no GPS feed), off by default | ? | ✅ incl. riders' own positions | ◐ Switzerland ? |
| Crowding | ◐ per-train forecast, shown only in the 3D station view | ? | ✅ rider reports + prediction (Switzerland ?) | ✅ prediction + rider reports (Switzerland ?) |
| Coach order / where to stand | ◐ in the 3D station view; needs the formation key | ? | ❌ | ❌ (one pilot in New York) |
| **Stops and lines** | | | | |
| Departure board found by searching a stop | ❌ only by tapping a stop on the map, or from AR | ✅ | ✅ | ✅ |
| Nearby departures when the app opens | ❌ | ✅ map of nearby stops | ✅ its signature home screen | ◐ |
| Line pages and timetables | ❌ (the engine has no list of lines) | ? | ✅ | ◐ |
| Favourite stops or lines | ❌ places only | ◐ saved journeys | ✅ | ◐ saved trips |
| Indoor station guidance | ✅ 10 stations in 3D, indoor position | ❌ | ❌ | ◐ indoor Live View; in Switzerland Zurich Airport only |
| Exact boarding point (kerb edge, bay) | ✅ | ◐ platform | ❌ | ❌ |
| **On the way** | | | | |
| Step by step, "get off here" | ✅ on screen | ◐ guidance in "My Journeys" | ✅ GO, its step-by-step trip guide | ✅ |
| Notifications (leave now, get off, delay) | ❌ | ? | ✅ | ✅ |
| Voice | ❌ | ? | ✅ | ? |
| Lock screen / Live Activity / works with the screen off | ❌ web page stops in the background | ? | ✅ | ◐ |
| Watch | ❌ | ❌ | ◐ | ✅ Wear OS |
| Notices a different vehicle than planned; "Already on board?" | ✅ | ? | ? | ? |
| Camera finds your vehicle | ✅ AR add-on | ❌ | ❌ | ❌ (Live View is for walking) |
| Share the trip | ◐ a link to the journey, not live progress | ? | ✅ live, no account needed to view | ◐ sources disagree |
| **Tickets** | | | | |
| Buy | ❌ link to the same connection on sbb.ch | ✅ all ZVV and many Swiss tickets, travelcards, SwissPass | ❌ in Switzerland | ❌ in Switzerland ? |
| Check-in/check-out, best price per day | ❌ | ✅ caps the day at a day pass; Half Fare/GA applied | ❌ | ❌ |
| Price shown | ◐ only when transport.opendata.ch matches the connection | ✅ | ◐ | ◐ |
| Which pass pays off | ✅ fare optimizer add-on | ◐ day cap only | ❌ | ❌ |
| **App** | | | | |
| Offline planning | ❌ map only | ❌ | ✅ timetables offline | ❌ |
| Install | web page (PWA), no store | native | native | native |
| Account and sync | ❌ all on the device (private, but lost on a new phone) | ◐ SwissPass optional | ◐ optional | ✅ |
| Languages | ◐ 249, machine-translated at runtime | EN, DE (FR/IT ?) | 10, translated by people | many |
| Screen reader, high contrast | ◐ audited in Chromium's accessibility tree, not yet with TalkBack; map content not reachable; no contrast setting | ? | ✅ claims WCAG 2.2 AAA, high-contrast mode | ? |

## What each does better

### ZVV app

1. **Tickets in the planner.** It sells ZVV and other Swiss tickets, travelcards and multi-journey cards. It has a
   check-in/check-out ticket that caps the day at a day pass and applies Half Fare and GA on its own. You can add
   companions, dogs and bikes, and load tickets onto a child's SwissPass. Refunds go back to the payment method in
   the app. This is the single biggest gap: we only link to sbb.ch.
2. **Disruptions.** It has an incident overview for the area. We only say what affects the journey on screen.
3. **Departure boards and nearby stops** from search and from the map. Ours need a tap on a platform dot at high zoom.
4. **Bike reservation and the Mobility/PubliBike layer** on the map.
5. **Saved journeys.**

Where it is weaker: tight changes are left out, so Google Maps sometimes finds faster trips in Zürich (Tages-Anzeiger).
Users call the home screen cluttered, and a popular "smart connection" view was removed. Check-in needs "Always"
location and mobile data for the whole trip.

### Transit

1. **Glance and go.** It opens on the lines around you with big live countdowns, with no search needed. It guesses
   where you are going and has a one-tap widget for four saved places. Nothing in ours shows departures before you plan.
2. **GO, its step-by-step trip guide.** "Leave in 2 min" and "This is your stop" arrive as notifications, with voice,
   on the lock screen (Live Activities, Dynamic Island, Android Live Notifications). It uses about 5 % battery for 20
   minutes. Ours lives only on the open screen.
3. **Honest departure states.** It tells real-time, timetable, skipped, cancelled and *likely cancelled* apart. Detours
   are drawn on the map with temporary stops.
4. **Riders as a data source.** GO riders' positions fill in where agencies give none. It also has crowding reports,
   short "Rate my ride" questions and a leaderboard.
5. **Line pages and favourite lines.** It has subscribable alerts per line.
6. **Offline timetables and trip planning.**
7. **Accessibility.** It claims WCAG 2.2 AAA and has a high-contrast mode, VoiceOver and TalkBack, step-free trips
   and walking speed.
8. **Micromobility.** It plans with bike-share and scooters, and routes bikes on safer paths.
9. **Live trip sharing.** The other side needs no account.

Where it is weaker: Swiss quality is unproven and there are no Swiss tickets. The free plan shows 3 results and hides
farther lines behind Royale, which users complain about.

### Google Maps (transit)

1. **Reach and habit.** Everyone has it. It is one app worldwide, crosses borders and shows some international trains.
2. **Tight changes.** Like ours, it does not pad changes with the official minimum.
3. **Notifications and watch.** It sends transfer and get-off alerts, has a commute tab with delay alerts, and shows
   transit directions on Wear OS.
4. **Crowding.** It has predictions plus opt-in rider reports.
5. **Indoor Live View.** It has AR walking arrows indoors at Zurich Airport and 1,000+ places worldwide, but not
   Zürich HB.
6. **Mixed modes** where partners exist. It also has Street View, saved trips and the Timeline.

Where it is weaker in Switzerland: guides and users report wrong platform numbers and missing rural PostBus trips. It
once lost IC, IR and RE trains at a timetable change. There are no exact boarding points, no coach positions and no
offline transit.

## Where we are ahead of all three

- **Where exactly to stand and how to get there.** We give the platform and kerb edge, a walk to the right door
  through arcades, passages and floors, and step counts. Ten big stations are in 3D with the change walked step by
  step and the coach chosen for the shortest walk.
- **"Already on board?" and the wrong-vehicle check.** It notices from GPS that you boarded another bus and offers the
  way on from it. None of the three does this.
- **AR camera.** It recognises the vehicle and reads its display to say "yours" or "not yours". Google's Live View
  only guides walking.
- **Leeway.** Under each ride it shows what else would do (other lines, the next one, walking) and every stop where a
  change works, drawn as a ladder.
- **Less outside.** It picks the journey with the least waiting and walking outdoors.
- **Honest waiting.** We don't say "missed" while you stand at the stop and no departure has been measured.
- **Tight but real changes.** We time changes by the walk at your own pace, plus your own extra change time.
- **Pass advice.** The fare optimizer compares GA, Half Fare and regional passes against your own trips.
- **Privacy.** There is no account, no advertising and no analytics. Saved places and search history stay on the
  device. Searches, journeys, positions and the walking and accessibility settings go to our engine, and some data
  to the services listed in Settings → Privacy.

## Gaps, by what they would bring

1. **Departures without planning.** A stop search should open its departure board, and the app should open on nearby
   departures, Transit-style. The engine already answers `Departures`. This is cheap and it is what people open a
   transit app for most often.
2. **Notifications.** Web Push from the service worker could send "leave now", "get off next", and delays or platform
   changes on a saved trip. It works on Android and on iOS 16.4+ once the app is added to the home screen. The server
   would need to send them, because a web page can't track in the background.
3. **Disruptions.** The national SIRI-SX feed on opentransportdata.swiss covers line and network alerts, construction
   and strikes. Show them on the journey, the line and the stop.
4. **Favourite stops and lines**, and saved trips with their departures on the home screen.
5. **Via stop** in the planner.
6. **Crowding in the journey list.** The forecast is already loaded for the 3D view.
7. **Tickets.** We can't sell, but we could deep-link the exact trip to more than sbb.ch, such as the ZVV app,
   FAIRTIQ and the regional check-in apps. We could also show the price for every connection, not just exact matches.
8. **TalkBack itself, and a high-contrast mode.** The screen-reader audit of December 2026 was done in Chromium's
   accessibility tree, not with TalkBack or VoiceOver. Stops and departure boards are only on the map, which a screen
   reader can't use. Transit sets the bar.
9. **Live trip sharing**, with progress and ETA.
10. **Bike-share and car-sharing** on the map at least, as ZVV does with Mobility and PubliBike.
11. **Offline timetable** for saved trips and nearby stops.

## Sources

- ZVV: [ZVV app](https://www.zvv.ch/en/service/apps/zvv-app.html), [App Store](https://apps.apple.com/ch/app/zvv/id1446767437?l=en-GB),
  [check-in FAQ](https://www.zvv.ch/en/service/apps/zvv-app/check-in-ticket/check-in-faq.html),
  [check-in limits](https://zvv.ch/en/service/apps/zvv-app/check-in-ticket/limitations.html),
  [ticket FAQ](https://www.zvv.ch/de/service/apps/zvv-app/ticketkauf-faq.html),
  [Mobility/PubliBike, 22 May 2025](https://www.zvv.ch/de/ueber-uns/zuercher-verkehrsverbund/medien/medienmitteilungen/2025/2025-05-22_partnerschaften-mobility-publibike.html)
- Transit: [regions](https://transitapp.com/regions), [App Store](https://apps.apple.com/us/app/transit-bus-subway-times/id498151501),
  [GO](https://help.transitapp.com/article/549-how-to-use-go), [GO crowdsourcing](https://help.transitapp.com/article/91-what-is-go-crowdsourcing),
  [line departures](https://help.transitapp.com/article/445-how-to-track-departures-on-your-transit-line),
  [Royale FAQ](https://help.transitapp.com/article/362-royale-faq),
  [accessibility](https://resources.transitapp.com/article/522-transit-and-universal-accessibility),
  [Six Colors, Feb 2026](https://sixcolors.com/post/2026/02/the-transit-app-gets-even-better/),
  [Share Trip, Sep 2026](https://nowtoronto.com/news/transit-app-update-real-time-sharing/)
- Google Maps: [transit directions](https://support.google.com/maps/answer/144339?hl=en),
  [offline maps](https://support.google.com/maps/answer/6291838?hl=en),
  [tickets in Maps](https://support.google.com/maps/answer/13485034?hl=en),
  [crowding partners](https://support.google.com/transitpartners/answer/9551309?hl=en),
  [Swiss real-time 2020](https://www.horizont.net/schweiz/nachrichten/google-maps-zeigt-infos-der-oeffis-in-echtzeit-180663),
  [Zurich Airport Live View](https://www.internationalairportreview.com/news/164688/zurich-airport-google-live-view-passengers-naviagte-terminal),
  [Wear OS transit](https://9to5google.com/2024/03/19/google-maps-wear-os-transit-directions/),
  [Tages-Anzeiger on fastest connections](https://tagesanzeiger.ch/zuerich/stadt/apps-verschweigen-die-schnellsten-verbindungen-in-zuerich/story/21581275),
  [Swiss travel apps guide 2026](https://www.tour-switzerland.ch/guides/best-apps-switzerland/)
- Ours: [journeys.md](journeys.md), [walking-routes.md](walking-routes.md), [train-formation.md](train-formation.md),
  [less-outside.md](less-outside.md), [ar.md](ar.md), [kante/docs/LIVE-API.md](../kante/docs/LIVE-API.md)
