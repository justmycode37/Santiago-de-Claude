# Android app, native and Classic parity

The Android app has two parts in one package. The native app (Kotlin, Compose, MapLibre) is what opens from the launcher. The Classic map is the web app bundled in the APK and shown by `WebActivity` on top of it. The checklist at the end distinguishes emulator checks from remaining device tests.

Sources are under `apps/android/app/src/main`. The key ones are `kotlin/.../compat/ClassicHandoff.kt`, `kotlin/.../MainActivity.kt`, `java/.../WebActivity.java`, `kotlin/.../storage/` and `kotlin/.../tracking/TRACKING.md`. Build steps are in [apps/android/tools/BUILD.md](../apps/android/tools/BUILD.md).

## What the others can do and Android can't yet

The most useful first. "Classic" means that the website inside the Android app has it.

| | iPhone | Website | Android today |
| --- | --- | --- | --- |
| Start page "Now": when to leave for home, work and saved trips | yes | yes | Classic |
| Last way home, and "Last connection" when choosing a time | yes | yes | Classic |
| Stops on the way, with time to stay | yes | yes | Classic. A shared trip keeps its stops, but "Replan" on the way goes straight to the end |
| Join a friend's shared trip from where you are | yes | yes | Classic |
| Explore: ideas for today, tomorrow and the weekend | yes | yes | Classic |
| Bell that hears of delays on every page of the app, with "5 more minutes" and "Find another way" | yes | no | The bell hears of them only while its trip is on screen |
| Next step and "Find another way" on the trip notification | yes | no | Only "Stop guidance" |
| Widgets for the next trip and saved places | yes | no | Only departures |
| Trip in the calendar | yes | yes | no |
| "Walk uphill" or "Walk downhill" at the start of a walk | yes | yes | Classic |
| Ski day planner; how far a hike still is | yes | yes | Classic |
| Hills, trees, landmarks and real vehicle models on the main map | yes | yes | Classic. Buildings and stations are 3D, hills only on the 3D terrain page |
| "Open now" as a button on a list of places | yes | no | Only by typing it |
| Order and symbols for saved places | yes | no | no |
| Open a GPX file from another app | yes | no | Only inside Hiking |
| Voice shortcuts and quick settings buttons | yes | no | Only shortcuts on the app's icon |

Small differences in how the same trip is shown are in [shared/example-trips/known-differences.json](../shared/example-trips/known-differences.json).

## By user task

| Task | Native | Classic or different |
| --- | --- | --- |
| Plan a trip, time, options, alternatives | Yes. Same walking, accessibility, mode and hill options as the web settings | Classic opens the current journey when asked |
| Search places, categories, coordinates, Swiss grid | The engine ranks the main results (without the server the [engine in the app](../apps/android/docs/engine.md) does). German, French and Italian labels for place types are resolved locally, preserving names and addresses. If the engine fails, the app searches local stations and bundled amenities. You can then choose to send the search text to swisstopo. | Classic also uses Photon and OSM for engines missing particular capabilities ([external-services.md](external-services.md)) |
| Departures at a stop, coaches, crowding | Yes, with transport.opendata.ch as a fallback where the engine has none | "Show it in the web app" on a station opens that stop's board in Classic |
| Follow a trip, get-off alert, lock screen notice | Yes, `FollowService` and `FollowAlarm` | Classic uses `RemindPlugin` for its own get-off alerts and trip notification |
| Departure reminder (bell) | Yes. The bell follows changes to the first boarding call and survives a later missed transfer. | The two views share a single pending departure alarm through `DepartureBridge`. Its notification returns to the view that scheduled it. |
| Map, satellite, live vehicles, tilt | **More** opens map controls. Enabling **Experimental alternative settings** replaces it with the **Satellite**, **Maps** and **Settings** bar. Pull up on Maps for layers. | Both views use the same choice of controls. Live vehicle positions are animated between updates. |
| 3D buildings and bridges | The tilted map shows surveyed swissBUILDINGS3D roofs nearby and vector extrusions farther out. The [3D terrain viewer](map-terrain.md#native-android-viewer) also shows the bridge decks and carries live vehicles across them. | Classic draws bridges on the main map and can combine parallel carriageways. |
| 3D terrain | **More → Views → 3D terrain** or **Maps → 3D terrain**. Tap a station name to return to its departures. | Classic drapes the main map itself over the terrain. |
| 3D stations, indoor walk, platform view | The 3D stations add-on includes translucent station models on the tilted map, indoor routes, sign matching, first-person walks and coach selection. | Both use measured station data. Coach shapes, windows and fittings are schematic. Sector signs guide boarding because precise door positions are unavailable. |
| Scan stop signs, AR camera | Yes, with the AR camera add-on. In 32-bit debug builds it names no stop and no departure (#756) | Classic is available if the camera fails. In native the gallery can identify a stop but cannot establish your indoor position. |
| Saved places, saved trips, history | Yes, shared with Classic through storage sync | See settings and history below |
| Share a trip or place, receive a share | Yes. A trip is its link alone and is written without a connection ([shared-trips.md](shared-trips.md)); a phone with 32 bits sends its text without one | A fragment native does not know goes to Classic |
| Fares and trip history | The journey shows a 2nd-class quote when available. Half Fare is in Settings. With the fare add-on, only confirmed journeys enter the fare history. | No web address, see routes |
| Hiking, events | Hiking includes imported GPX files and an interactive height profile. Event search matches original and translated words using the on-device catalogue. | Both have a web address, see routes |
| Places on the map, ski, MTB | Add-ons. Ski and bike routes keep the selected area and alternative across a public transport lookup in the same session. The piste viewer can zoom and reset the operator’s image on supported maps. | No dedicated web address, see routes |
| Language | English, German, French and Italian work offline, including structured walking directions. Other languages use Google Translate after consent. | Native only sends allowlisted app text. Unrecognized dynamic sentences can stay in English. |
| Widget, launcher shortcuts | The departures widget follows the app language for German, French, Italian and English. Home, Work and Departures use the Android language. Recent trips use your labels. | Shortcuts open `#go=` links |
| Introduction and demo | Yes | Classic has its own onboarding |
| Developer options and other web-only settings | Not shown | Kept as stored |

## Routes and link handoff

Android opens the rides in a web snapshot through the timetable. Sending snapshots and reading them without a timetable are tracked in [#791](https://github.com/justmycode37/Santiago-de-Claude/issues/791).

`MainActivity.handleLink` decides what each incoming link does.

| Incoming | Result |
| --- | --- |
| `#settings`, `#settings/addons`, `#hikes`, `#hike/<id>`, `#event/<id>` | Native panel. An add-on that is off is offered first |
| Snapshots (`#j1.…`), letters and digits (`#Jsru3aQDnx5`), older `#r=…` | Native [shared trip](shared-trips.md), after the words below. A bad one says "This shared journey could not be read." |
| `#go=home`, `#go=work`, `#go=recent` | Native shortcut trip |
| `#go=board&id=<UIC>`, `#go=departures` | Native stop board. Departures opens the nearest board within 1 km. It waits up to five seconds for a permitted location fix, then uses the map centre. **Search places → Departures** opens the list directly. |
| `#go=share…`, `geo:`, shared text | Native place and trip. Outside Switzerland the pin is refused |
| Any other non-empty fragment | Classic, with the validated parser |
| Reminder with resume flag | Classic, reopening what was open |
| Notification Follow action, departure reminder tap | Native follow panel or journey |

Accepted are `justmycode37.github.io/Santiago-de-Claude`, plus `text/plain` shares and `geo:`. They are not verified app links, so Android opens them here once "Open supported links" is on. Shortened Google Maps links are followed for their coordinates (`WebActivity`, `incoming/MapsRedirects.kt`).

Native to Classic uses only addresses the web already reads. `ClassicHandoff.fragment` builds `#hikes`, `#hike/<id>`, `#event/<id>`, `#go=board&id=<UIC>`, `#go=share…`, `#settings` and `#settings/addons`, and refuses an id or coordinate that does not validate. Pins must lie in the web's Swiss bounds and labels are cut to one line. Ski, MTB, fares, AR, places and 3D stations have no address, so Classic opens with the current journey or the bare map. A hike id the web does not know opens its list. Back closes web layers one at a time and then returns to native.

## Settings, history and upgrade safety

- Release APKs require 64-bit Android 8.0 (API 26) or later (`arm64-v8a` or `x86_64`). An update keeps the package name and launcher component. Check the certificate and version code against your earlier APK before installing ([BUILD.md](../apps/android/tools/BUILD.md)). Keep the old app installed so its data remains available.
- Native keeps its data in its own preferences and does not read Classic on every start. `WebStorage.needsImport` reads Classic's local storage once per bridge version in an empty WebView with network blocked and no file access. That read changes nothing on the web side. On first use the app waits for [asynchronous WebView startup](https://developer.android.com/develop/ui/views/layout/webapps/optimize-webview-startup) before creating the storage view. A slow handoff to Classic shows progress and can be cancelled.
- Shared keys are saved places, saved trips, search history, settings, language, theme, onboarding, add-on switches, last location, map view, time mode and events settings. Add-on records cover fares, hikes, ski and MTB ([storage.md](storage.md)).
- On entering Classic, native exports only fields it changed. On return it reads again and merges. A side that did not change gives way. Items merge by id and a new Home or Work never replaces an old one. A deletion on one side stays deleted. Settings keep fields native does not know.
- A failed import is retried a limited number of times per bridge version and nothing is removed on either side. Entering and leaving Classic tries again.
- The first MTB history format is read from Classic and converted in place of being edited.
- "Search history" off stops saving. "Clear search history" empties recents. Launcher shortcuts for recents are only offered while it is on ([search-history.md](search-history.md)). "Trip history" is off by default and stays on the device.
- "Reset all settings" restores preferences, theme, half fare and community filters.

## Background policy

- The native map requests location and heading only while the activity is resumed. Full-screen settings, the introduction, favourites and the fare screen release those listeners unless a trip, an explicit location request or sport measurement needs them.
- Following a trip starts a foreground service of type location only with location permission. The notification options decide its content ([TRACKING.md](../apps/android/app/src/main/kotlin/app/omniroute/santiago/tracking/TRACKING.md)). With both notice and get-off alert off, updates stop when the screen is left.
- Get-off alarms and the departure bell use exact alarms where Android allows them and inexact ones otherwise, so delivery can be late. The native bell and future get-off alarms are restored after boot and after an app update. This uses the saved schedule without starting background location. A notification that was already posted stays claimed.
- The widget refreshes by an inexact alarm that does not wake the phone, and never uses location.
- Notification permission is asked on Android 13 and later when a reminder or notice needs it.
- The screen stays on in native only while a trip is followed. Classic has its own policy.

## GPS and network providers

- Native uses the platform `LocationManager` with no Play services. The visible map prefers the fused provider on Android 12 and later and otherwise GPS and network. Approximate permission is accepted.
- The service asks for fused, otherwise GPS when precise and network at five seconds or slower. `FixPolicy` rejects stale or out-of-order samples and the visible map drops fixes older than two minutes.
- Classic's WebView grants location to its own origin as soon as coarse permission exists.
- A position goes to the server only inside a request, such as a trip start, and as the squares of the map that the [engine in the app](../apps/android/docs/engine.md) loads. Live vehicles are asked for by map area.
- Fare lookup sends station ids and scheduled times. A place share carries a name and a pin only. Cleartext HTTP is off.
- Sign recognition runs on the phone. The camera loads ONNX Runtime when processing frames. Its automatic telemetry provider is removed and telemetry is disabled on the runtime environment. Up to five confirmed live sign readings are eligible for the next station view for two minutes. The indoor tracker requires a recent, accurate fix near that station to use them. It can compare a line and destination against cached departures. Neither camera frames nor sign text are uploaded by this flow.

## Data sources

| Source | Used by native for |
| --- | --- |
| Kante engine, on the server in [`shared/server.json`](../shared/server.json) | Trips, walks, live, departures, search, formation |
| swisstopo vector tiles | Streets, place names and the main map’s fallback buildings |
| swisstopo 3D Tiles | Surveyed buildings in close tilted views on the main map and in 3D terrain, when Buildings in 3D is enabled |
| swisstopo WMTS and Mapterhorn | The 3D terrain screen and the hiking route layer |
| swisstopo `api3.geo.admin.ch` | Hiking routes, search, profiles and geometry. Optional search for addresses and natural features after an engine failure |
| transport.opendata.ch | Ticket prices and coach order or crowding where the engine has none |
| LiftRadar | Lift status in the ski add-on |
| Google Translate | UI strings for languages that are not bundled |
| Bundled in the APK | Classic web app, public events and amenities, stations, ski and MTB networks, bridge tiles, search categories, languages, line colours, translation keys |

Piste map pictures and place photos load from their own hosts only when shown. Mapillary and Panoramax are links. The full service list is in [external-services.md](external-services.md).

## Manual test checklist

The primary test device is an Android 17 (API 37) x86-64 emulator with host
graphics and a 411 dp display. A second Android 16 (API 36) emulator covers
360 × 640 dp and enlarged text. These checks do not establish physical-device
performance, sensor accuracy or alarm delivery in Doze.

- [x] On an empty Android 17 profile, skip the demo, select Brisk and fewer stairs, search for Bern, deny location and plan from Thun manually. The live RE 1 and S1 appeared.
- [x] Update over the earlier 0.2.500805 wrapper retained Bern, the 5.5 km/h walking speed and fewer-stairs preference
- [x] A separate direct upgrade from 0.2.500805 retained Italian, Lausanne, 4 km/h and wheelchair routing. Android kept the original installation time and application ID. The app opened the map without repeating the introduction.
- [x] Open a toilet by its symbol at Bern station, tap it again and check that the card stays open. Scroll the French search results, open the Santa Lucia card and return to the same rows and sheet height.
- [x] Slide from Maps to Settings and back on the optional bar. Pull up on Maps, toggle toilets five times and verify that the pins disappear before closing the picker. Relaunch and verify that drinking water stayed on and toilets stayed off.
- [x] Check the whole Bern–Zürich line and both endpoints between the planner and credits at 360 × 640 dp with enlarged text. Open journey details and reach the walking steps above the Start bar.
- [x] Close full-height Bern–Zürich details on the smaller phone. Check that the single search field returns and the route area fills the available map. Repeat after panning and check that closing keeps the manually chosen view.
- [x] Open the walk from the Bern main underpass to platform 2. Check that the 3D route changes level, the platform label stays clear of nearby shops and Step-free takes a ramp in first person.
- [x] Tap Bern in 3D terrain and check that its departure board opens. Check the dark relief map and station and vehicle labels at two zoom levels.
- [x] Open a native saved train in Classic and change the newcomer setting there. Returning to native shows the new setting
- [x] Plan and save Bern to Zürich HB, see delay and platform change, open the coach order and view the train in Bern’s 3D model
- [x] Compare the 297 m, four-minute walk from Bern to platform 8 against the same connection in Classic. Read the French underpass directions, select coach 5 in 3D, play the walk from platform 12 and check the arrival cue for sector C
- [x] Open a `geo:` link, plan a walk and compare the instructions with the French notification
- [x] Scrub the ViaBerna profile and keep its trail visible while routing to the end
- [x] From Saas Fee, look up public transport to Belmont. Back restored the selected restaurant. Repeat for the 11-minute Spielboden route and check it stays selected. Zoom, drag and reset the operator’s piste map
- [x] Open the Speak-Out dinner from a link and switch to Classic. Confirm the same event and address, return to the native card and find it with “repas Zurich” when no filters exclude it
- [x] View 3D buildings, an arch bridge and moving traffic in map and aerial views in Bern
- [x] Save Thun Panorama in native and find it beside Bern in Classic. Verify a Classic setting change on return to native
- [x] Delete Thun Panorama in native, check that Classic shows only Bern in the favorites row, and return to find only Bern in native
- [ ] Open each add-on from the menu, then use its "Web version" button and press Back
- [x] Open a shared 19:00 Bern–Zürich `#r=` link, a `geo:` link and a Google Maps URL for Kunsthaus Zürich via the app’s share target. Links targeted the app directly. Browser defaults are separate.
- [x] Open `#hike/s%3A2.09` with Hiking off and accept the offer. Check the Laupen–Bern stage in both views, then open the link with Hiking on
- [x] Check Android’s registered shortcuts, open the Home and Work pickers, get the live Bern, Hauptbahnhof board and reopen Bern–Belmont through the recent-trip shortcut URI
- [ ] Launch each shortcut from an actual icon menu. The emulator’s launcher exposed only system actions, so the URI tests above targeted the app directly.
- [x] Place the widget, refresh it and open the departures board. Switch between German and French
- [x] Follow IC 1 with location enabled and stop guidance from the system notification
- [x] Revoke location and notifications during a trip. Restore the trip after process termination, see the warning, restore approximate location and open notification settings from guidance
- [x] Turn off the trip notification with get-off alerts on. Check the generic service notice, turn both off and check the notice and stop alarm disappear, then restore both and check one alarm returns
- [x] With the app in the background, receive one French IC 81 reminder at the scheduled time and tap it to reopen the correct trip, live delay and platform
- [x] Check that a native departure bell survived an emulator reboot and a signed APK update. Moving the same trip to Classic left one pending alarm, and cancelling it there cleared it on return
- [x] Follow IC 1 with the screen asleep for almost eight minutes. Android recorded one get-off alert for Zürich HB at 18:25:18.014, booked for 18:25:18. The notification was in French and no stop alarm remained. This checks screen sleep on a powered emulator, not deep Doze on a phone.
- [x] Switch from precise to approximate location through Android settings and check that guidance recovers without requiring precise access
- [x] Turn on airplane mode and turn off Wi-Fi during IC 1 guidance, keep the itinerary and the time of the last live answer, then recover live times on reconnection
- [x] Change the font scale, enable dark mode and replay the introduction
- [x] Rotate the Bern–Zürich results with IC 81 selected. Both pins and the whole route are visible below the landscape search fields. Rotate back and check that the 19:00 selection remains.
- [x] Enable the AR camera after updating, allow access once and check that the on-device vehicle detector processes emulator camera frames. Verify that the saved Lausanne station displays “Treno” in Italian.
- [ ] Check 3D terrain, 3D stations and the AR camera on a physical device without Vulkan
- [x] Change bundled languages. Search for Spanish, check that the app asks for consent to Google Translate and cancel. English stays selected.
- [ ] Verify live machine translation with an opted-in non-bundled language
- [x] Turn off search history and check that the two recent shortcuts disappear. Clear history, turn it back on and visit Classic. Both views retain Bern and two bookmarked trains. The three built-in shortcuts remain.
