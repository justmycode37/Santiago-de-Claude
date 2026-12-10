# Progress (overnight work, December 2026)

A working note for picking up again after a limit or a restart. Remove it before this branch is merged.

## Branches

- `t3/qol-android`: PR #228 to `main`. It holds the quality-of-life changes: search ↖, two-finger turning, the phone
  fixes, 1,229 station exteriors and the review fixes. Fixes found by a review go there.
- `t3/zurich-3d`: this branch, made from `t3/qol-android`. It holds the 3D work in Zürich, then whatever comes next.
- Push only these branches, never `main`.

## Done

- PR #228 is open. CI passes and it merges cleanly. Codex and Gemini reviewed it twice, and their findings are fixed:
  - station exteriors are tried again after zooming out;
  - tap areas no longer reach into the next row;
  - ↖ no longer takes back a word you typed;
  - a twist that starts with the fingers close together can turn the map;
  - a live update no longer snaps a sheet you are dragging.
- Merged here:
  - **Every building in Switzerland in 3D** on the tilted map (swissBUILDINGS3D from swisstopo, switch "Buildings in 3D").
    Seen in the APK on the emulator at Zürich HB.
  - **A buzz before your stop** while you follow a trip (switch "Vibrate before your stop").
  - **Home and Work shortcuts** on the app's icon (`#go=home`, `#go=work`). Tested in the APK, from a cold start and
    while the app is open.
  - **Six more detailed stations**: Winterthur, Oerlikon, Olten, Aarau, Chur and Zollikofen.
  - **Share a place with the app** (Android's share sheet, `geo:` links, the web app's `share_target`): the trip there.
    Tested in Chrome and the APK.
  - **Reminders with the screen off** (APK only: a native `Remind` plugin with exact alarms): a bell to be told when
    to leave, and your stop while the app is out of sight. Tested on the emulator.
  - **Translation**: place names and addresses in the place sheet stay as written and are not sent to Google.
- Fixed from the two building reviews: the redraw loop that kept the map from resting, the crash after a lost WebGL
  context, GL leaks, the cache count, a worker or tileset that fails. Checked on the emulator.
- **Trip on the lock screen** (APK): a quiet notification with the trip's live line while you follow it.
- Fixed from Gemini's review of sharing and reminders:
  - a reminder is for one departure;
  - reminders are kept across a restart;
  - a reminder never comes twice;
  - Start asks for the permission to notify;
  - shared text is read more carefully: map links, addresses over several lines, no coordinates read out of prose.
- **The app started again by Android** opens what was open (a journey, followed too) instead of the bare map
  (`resume.ts`, `?resume=1`). Checked on the emulator by killing the process.
- **Larger text** (Android's font size): the journey's live row and the action bar fit at 130 %. A change of the
  font size no longer restarts the app.
- **No connection**: journeys and departures say so, and load by themselves once the phone is online again.
- **Sharing**:
  - Santiago is left out of its own share sheet.
  - A journey link passed on in a chat and shared to the app opens that journey.
- **"Stop following"** on the trip's lock-screen notification. It doesn't open the app.
- Gemini's second review (reminders v2, resume, larger text): all 15 findings fixed. Among them:
  - the app starts at its link or `?resume=1` (Capacitor's start path), so no start page loads first;
  - a trip that ended over half an hour ago is no longer followed again.
- Merged `zurich-stations-3d`: Stadelhofen, Hardbrücke, Enge, Wiedikon, Wipkingen, Tiefenbrunnen and Stettbach in 3D,
  plus exteriors for 13 stations. Altstetten and Flughafen were skipped (OSM's data is not good enough there).
- Merged `buildings-3d-fixes`: all 8 remaining building findings fixed. Data while following a ride is halved, slopes
  are placed right, frame spikes are gone, and the failure paths work.
- **Your last two places or trips on the app's icon** (Android), beside Home and Work: each plans that trip again.
  Tested in the APK: with the app open, from a cold start, and with an entry no longer in the history.
- **The app survives its WebView's renderer ending** (Android taking its memory, or a crash): the screen is made
  again and opens what was open; twice in a minute, the bare map. Tested with CDP `Page.crash`.
- **A reminder tapped after the app was swiped away** opens its journey (`?resume=1`), not the bare map.
- **A journey reopened with no connection** shows the copy kept of it ("Your journey as it was at 00:41": each ride's
  times, line, stops, platforms). Tested in the APK: airplane mode, the process killed, opened from Recents; back
  online, the live journey replaced it.
- **Live times out of sight while you follow** (they stopped while hidden before), and **a notification with sound
  for a cancelled ride or a changed platform** since you last looked. Tested: 3 engine calls in 75 s with the screen
  off (`?clock=` to make the trip live); the alerts in `tools/test_trip_changes.mts` (no real change can be made).
- **Screen reader**: merged `a11y-screen-reader` (an audit of Chromium's accessibility tree: search first, rows
  named, focus to each sheet's heading, journeys name their lines, platforms in words, live changes said once, the
  time sheet inert while down). Then TalkBack on the emulator: the dimmed area, the map's dots and the trip pins
  no longer read; "CHF 20.80, Full fare".
- **Departures** in the empty search: the board of the stop nearest to you, with up to 3 other stops near you in a
  row under its name to switch to (at a station the nearest is often its bus stop). Tested in the APK.
- Merged `buildings-3d-fixes-2`: Gemini's third buildings review fixed (8 of 9). The see-through mask and the
  buildings come back after a lost WebGL context; a building on a slope stands on its lowest corner; failed cells
  are tried again without the map moving; nothing is fetched while the page is hidden; the cell under the map's
  middle is always drawn. Left: aborting cells in flight when you flatten the map (their bytes are kept).
- **The tilted map after Android takes its WebGL and gives it back**: MapLibre handed the old terrain's drape
  textures to the new painter, and the app's pool of kept drapes held on to them (a white square over the land, a
  tile's route missing, a WebGL error each frame). Fixed in `terrain.ts`; tested with `WEBGL_lose_context` while
  following a ride over Bern.
- Gemini reviewed tonight's features (17 findings). Merged `review-fixes-journeys` (all 7 of its share: change
  notifications seeded before the first poll, a platform missing from one poll kept, 2 min of grace for a ride due,
  one notification listing every change; the journey copy kept while a trip is planned again, cleared when it
  closes, shown only for the trip reopened; live-say not repeating a cancellation; shortcuts given again when
  refused). The wrapper: a renderer ended in the background makes the screen again only as the app shows (tested
  with `Page.crash` in the background), Recents before a notification's resume, refused shortcuts reject.
- Merged `zurich-stations-3d-2`: **Zürich Altstetten in 3D** (the underpass, the west tunnel, lifts; its platforms
  from the cadastral survey and SBB's kerbs, where OSM has none). **Zürich Flughafen stays out**: OSM tags every lift
  from its hall `access=delivery`, and the hall's height has no measured source (docs/station3d-solid.md says what
  someone on site would need to check).
- The APK wrapper is at `../Santiago-de-Claude-apk`, a local git repo with no remote. Build it with
  `node build-apk.mjs [ref] [--no-drive]`.
  - It registers the Home and Work shortcuts.
  - A link that arrives while the app is open loads without a reload.
  - The service worker runs in the APK, so a map seen before draws offline.

- Merged `review-fixes-a11y`: the review's search-focus and screen-reader findings (the empty search list no longer
  closes when TalkBack presses ×, Set home or Clear; a failed plan is said; focus stays on the bell, a tab or a step
  in any language; toasts said while Settings is open; Escape closes the time sheet; the place sheet's focus). A
  visible Cancel on the time sheet was left out (Escape, Back and a tap outside close it). Checked in the APK: × on
  a focused history row keeps the list open, focus back in the search box.
- A stop's board names a railway's whole stop a Station. The APK's icon has a monochrome layer for Android 13's
  themed icons (checked on the emulator's home screen).
- **The Departures card opens under the stop** (the stop is flown to the upper part of the screen, not under the
  search bar), and **a departure on any board is a button**: it follows that vehicle on the map, the card saying when
  it leaves that stop. A stop's own icon (bus, tram, train) in the board's dot. Tested in the APK.
- Gemini reviewed tonight's fixes (7 findings), all fixed: a ride no longer cancelled leaves the change notification;
  the journey copy is offered only until the reopened trip has shown; a shortcut leaves now; 3D buildings come back
  after the setting goes off and on during a retry pause; a partial translation is kept for the screen reader. In the
  wrapper, a shortcut or "Stop following" while the page's renderer is dead is kept for the new screen (both tested
  in the APK: the renderer crashed out of sight while following, then the Home shortcut, then Stop following).
- The station 3D view ends the emulator (SwiftShader and ANGLE both segfault in three.js): check it on a phone.
- Merged `zurich-stations-3d-3`: **Wollishofen, Selnau, Affoltern, Seebach, Leimbach, Saalsporthalle and Brunau in
  3D**. Giesshübel, Manegg, Binz, Triemli, Schweighof and Friesenberg were left out as single side platforms near
  street level (nothing to cross).
- **Boards**: each row's platform where it is news, a changed one marked, cancelled departures listed as cancelled
  (they were left out), and **Later departures** (6 more at a time; a card grown past the screen moves up and
  scrolls). Tested in the APK at Bern.
- **A sheet held before it is dragged moves** (Android selected its text instead, with the copy bar).
- **The trip as an Android Live Update**: a status-bar chip ("05:02", "4 min") and the notification on top of the
  shade. Checked on an Android 17 emulator (the first Android 16 release does not promote it). An hour or more
  before the start the notification says when it starts.
- **Location or notifications off for the app**: the toast says so as the app's (not a site's) and has a Settings
  button to Android's page for the app. Tested in the APK.
- APK in Drive: `santiago-t3-zurich-3d-20261210-0200-a89baa8c.apk` (everything above).
- **A departures widget** for the home screen: a stop's card has a button that places it (the launcher's dialog);
  it asks the engine itself, up to 8 rows with platforms, delays and cancellations, light and dark, ↻, and a tap
  opens the stop's card. Checked on the Android 17 emulator with Bern. Being reviewed.
- **No talk of a browser in the app**: the onboarding says Android asks for the location; the camera and location
  messages point to Android's settings; saved fares are "on this device". The train icon has its lights (it looked
  like a bus).

- **Widget review fixed** (Claude found 4 real problems): a stop the engine knows only without "Parent" no longer
  says "No connection" for good (it asks again without it and keeps the id that works); the widget's receiver is not
  exported (other apps could point it at another engine); a failed ask is retried in 3, 6, 12 min (it waited 20+);
  stops asked side by side within 8 s (a slow network could pass the broadcast's limit); the changed platform's
  colour follows dark mode; badges as the page's; a widget without a stop opens the app as it is. Tested on the
  Android 17 emulator (pinning still works, fallback, unknown stop, offline, dark mode).
- **Gemini's review fixed** (11 findings): the fares' CHF fields take text again; a sector-only move is no platform
  change ("12, not 12"); a card off the top moves down; a redrawn board keeps the focus; a closed board is not
  reloaded; the notification an hour off says when it starts even without a line; the chip goes after arrival and
  does not count to a cancelled ride; the offline copy is not shown for another start or time; the 3D overview's
  levels whole; the toast's Settings button; in the wrapper, "Stop following" during a restart is kept, and an old
  screen's dead page no longer breaks the new one.
- **A stop's board from the search**: "Departures" at the end of a stop's grey line. **A board opened from the
  widget stays put** as your first position comes (the map jumped to you). Both tested in the APK.
- Merged `zurich-stations-3d-4`: **Wetzikon, Uster, Dietikon, Wädenswil, Thalwil, Effretikon, Bülach, Wallisellen,
  Rüti ZH and Schwerzenbach in 3D** (Schlieren left out: no measured height for its bridge's south end). All 17 new
  models of tonight load and draw in desktop Chrome without errors (the emulator draws the 3D view only with `-gpu host`).
- APK in Drive: `santiago-t3-zurich-3d-20261210-0246-8c73b5ab.apk` (everything above).

- **Second review round fixed**: Claude on the web fixes (6: the stop's grey line kept from the translation, the
  row's name for a screen reader, the Departures tap area, a board that loaded late no longer pans a map you moved,
  the Later scroll, half levels); Gemini on the widget fixes (6: restored widgets with overlapping ids, an older
  answer replacing a newer one, the failure backoff, the asks' threads, Stop following's thread).
- **Departures near you** on the app's icon (a long press, beside Home and Work). **A haptic tick** as a long press
  opens the pin menu and as a pin is picked up. **The widget's dialog** shows the stop's own widget with its rows,
  and the new widget has them at once; the widgets' list shows a sample (Bern). All tested on the Android 17 emulator.
- APK in Drive: `santiago-t3-zurich-3d-20261210-0300-ed440dd5.apk` (everything above).

- **The widget resized**: as many rows as its height holds whole (5 at its smallest, none cut in half), drawn again
  from what it had, with its last status. **A tap on a stop the base map shows** (a station's square, a tram or bus
  stop's icon or name) opens its board at any zoom, before the stop's dots show. **Dark mode**: like your device,
  off or on (once switched, the device's setting came back only with Reset all settings). **Landscape**: the
  camera's cutout band beside the page takes the theme's colour (it stayed white beside a dark map).
- Tested on the Android 17 emulator: all of the above, offline and back online, landscape, search's fill button,
  and the 3D view (Zürich HB, the way to platform 43) once the emulator ran on the PC's GPU (`-gpu host`; its
  software renderer crashed on the 3D view). The 3D view is the **3D stations** add-on: a new install starts
  without add-ons (Settings › Add-ons › Get).

- **The 3D view's signs** write a level below ground with a minus sign (↓ −2 Passages), and the step at hand takes
  two lines when the sheet is small ("…through Halle Landesmuseum" was cut off).
- **Eight more canton Zürich stations in 3D** (merged `zurich-stations-3d-5`): Horgen, Dübendorf, Meilen, Dietlikon,
  Oberglatt ZH, Affoltern am Albis, Bassersdorf, Pfäffikon ZH; 49 detailed models now. Glattbrugg, Regensdorf-Watt
  and Küsnacht ZH are left out: their island platforms' only way in is an underpass whose depth would be a guess
  (docs/station3d-solid.md). Worth checking on a phone: Horgen's step-free way over the footbridge lifts;
  Dietlikon's island ramps (15–17 % in OSM, so not step-free in the model); Pfäffikon ZH's underpass ramps.
- **Four more canton Zürich stations in 3D** (branch `zurich-stations-3d-6`): Stäfa, Kloten, Richterswil, Männedorf;
  53 detailed models now. Bubikon is left out: the underpass that is its main way to the island has no measured depth
  (docs/station3d-solid.md). Worth checking on a phone: Kloten's ways from the street into the underpass (the
  forecourt ramp is drawn 16 m for 4.4 m, so nothing from the street is step-free in the model); Stäfa's west ramp
  (13 %) and the west underpass left out; Richterswil's Strandweg (11 %) and the ramp from the sunken forecourt;
  Männedorf's Brunngasse stairs.
- **Six more canton Zürich stations in 3D** (branch `zurich-stations-3d-7`): Nänikon-Greifensee, Rümlang, Uetikon,
  Birmensdorf ZH, Kilchberg ZH, Herrliberg-Feldmeilen; 59 detailed models now, none left out. Worth checking on a
  phone: Nänikon's covered ramp (16 %); Rümlang's ramp to the bus stop, which ends on a landing 1.4 m below it (a
  32 % piece, so the island is step-free only from Klotenerstrasse); Uetikon's west underpass (terrain's floor taken
  over its 20 steps); Birmensdorf's switchback ramp under the station building (8 %, its length from the tunnel's
  shape) and its 34 steps down to Bahnhof Süd; Kilchberg's lifts (OSM draws them beside the footbridge, linked to it)
  and the 24 % path beside the north stairs; Herrliberg-Feldmeilen's north-west ramp (11 %), the only step-free way to
  the island.

- **Larger font sizes** (Android's 130 % and 200 %): the widget's times whole and its status no longer over the first
  row, its rows measured with the font; a stop's card wider with its text and its times whole (in `ch`, which grows
  with the WebView's text zoom where `em` and `px` do not).
- **Gemini's review of this round fixed** (9 of 10; the tenth, the widget at large fonts, was done already): a stop
  tapped while the platform data loads gives way to a newer tap; a layout's half levels (−0.5) no longer read as a
  second 0; the widget's rows for portrait and landscape both (an update while another app was turned gave the home
  screen landscape's rows), and Loading kept when resized before its first answer; the theme choice kept in memory
  (storage off), followed from another tab, and the bar's colour right after the device turns dark with Settings
  open; a dark start paints the bars dark at once.

- **Big text in the trips and Settings**: at 200 % the trips' times, bars and platforms fit (their columns grow with
  the text's zoom, `--tz`), the last line takes two when it must, and Dark mode's choice gets a line of its own; at
  the normal size nothing moved (measured: 46 px columns, a 280 px card). docs/development.md, "Larger font sizes".

- **TalkBack pass on the emulator** (Chrome's accessibility tree of every screen: map, search, trips, a trip's
  details, boards, Settings, Add-ons, Language, the introduction, the 3D view): a delay is said "1 minute late" (it
  was "plus 1 prime"); the suggestions list has a name; Settings' Set/Change/Remove and each add-on's "About" name
  their place or add-on; the 3D view keeps TalkBack inside it (the search and the board behind were reachable);
  "Start ›" says "Start". One watcher for larger text instead of two.
- **A stop's board closes when a trip's start or destination is picked** (it stood over the trip, at a stop the map
  had left).

- **Directions on a stop's board**: a trip to the stop (as the engine's station), beside the 3D view.
- **Smaller fixes, from the emulator**: no focus ring on a place card's title or a stop's name after typing in the
  search; "Pl. 43/44" no longer runs into "Leave in 6 min" (its column grows for a long label); the debug APK no
  longer logs each of the barometer's four readings a second (wrapper: Capacitor's bridge logging off). Checked on a
  360 × 640 dp screen: trips, a board, Settings and the 3D view fit.
- **Gemini's review of this round**: a board closed under the search left its layer below the trip's, so a restart
  lost the trip (now it closes after the search); a board still waiting for the platform data gives way to what came
  after; Settings opened over the 3D view stays usable; the 3D view does not open over an overlay you moved on to;
  what the page adds behind it is inert too. Not taken: the probe in <head> reading 16 px at first paint (measured on
  the emulator at 200 %: its first value is 2, before <body> exists).
- The trip once lost as Android restarted the screen (a display-size change) was that review finding: it had been
  planned with a board open, so its layer sat above the board's and nothing was kept. Fixed with it.

- **A board on a phone held sideways**: it is fitted again as the phone turns (on the map's own resize), its list may
  be two rows on a short screen, and a card under its stop moves down into the room a shorter list makes (it stayed
  off the top, Directions off the bottom). Checked turning on the emulator: 66–329 px of 359.
- **Claude's review of the newest round** (4 bugs, 1 risk, all fixed): the 3D view's watcher and keys act only while
  it is on top (a dialog or the introduction opened over it went inert; Escape closed Settings and the 3D view);
  asking for a board no longer stops one still loading ("Loading departures…" for good); Directions has its own class
  (tools/perf/station3d-bench.mjs took it for the 3D button); the platform column takes at most 45 %. The import cycle
  platforms.ts ⇄ trip-ends.ts was checked: same load order as before.

- **A departure followed from a board shows its vehicle**: Live vehicles are off in Settings by default, so the live
  layer never asked for it, and the camera followed an empty map ("Approximate position"). Now that one vehicle is
  asked for and drawn at any zoom. Where the live data still lacks it, a dimmed marker with its line sits where its
  times place it. The vehicles' canvas is hidden from TalkBack. Tested in the APK (tram 9 at Bellevue; the live feed
  blocked over CDP for the marker).
- Merged `zurich-stations-3d-7` (59 models); all six draw in headless Chrome without errors.
- APK in Drive: `santiago-t3-zurich-3d-20261210-0523-95c46e17.apk` (everything above).
- **Five more canton Zürich stations in 3D** (branch `zurich-stations-3d-8`): Erlenbach ZH, Oberwinterthur,
  Bonstetten-Wettswil, Dielsdorf, Fehraltorf; 64 detailed models now. Glanzenberg is left out: its island's only
  step-free way is an underpass whose ramps and stairs all lie under the platform roofs, with no step count, so nothing
  measures its depth (docs/station3d-solid.md). Worth checking on a phone: Erlenbach's covered ramp along track 2 into
  the underpass (11 %, under a roof terrain cannot see through), the stairs inside its station building (OSM draws them
  3.3 m long for 3.8 m; redrawn 6.4 m) and the stairs from the island's south tip to the Lerchenbergstrasse bridge, left
  out; Oberwinterthur's ramps (the forecourt's under the canopy, 11 % drawn and about 9 % real, and the one inside the
  island, 11.5 %, its only step-free way), whether its platform 2 is used, its north underpass and the 12 steps to the
  Gleisweg, left out; Bonstetten-Wettswil's east switchback ramp (8 % and 10 %, its landing placed by 10 steps);
  Dielsdorf's island ramp (10 %) and the footway the model adds across the bus lane at its bus station; Fehraltorf's
  underpass, measured only at its open forecourt (3.0 m below the platforms, 2.4 m under the rails, so the floor
  probably dips under the tracks). OSM: Glanzenberg's steps way 637079454 carry `level=-12`.

- **Trips on a phone held sideways**: the list of journeys showed none at its middle height (the search card took
  half the column). Raised, the sheet now takes the whole column and the card steps aside; the list opens raised.
  Checked in headless Chrome at the emulator's sizes (the emulator stopped at its 2-hour limit).
- **The introduction held sideways**: its drawing filled the screen and the question was below it; now a smaller
  drawing, and the answers side by side (going on at the right). The demo itself fits as it was.
- **A place card held sideways**: its photo took half the card and pushed Directions below the edge; on a short screen
  it is 26 % of the height (107 px at 411), and the name, hours and actions show. Menu and Settings were fine.
- **The 3D view**: on a screen at least 740 px wide its floor column runs the whole height (the sheet, centred, is
  never under it; with the sheet raised it had 28 px and scrolled); in dark mode the floor-change chips ("Stairs
  down to −1") have a light ink (they were 1.5:1). Measured in headless Chrome, dark and light.
- During a journey, a departure followed from a board keeps its vehicle.
- **Gemini's review of these** (9 bugs, 1 nit, all fixed): a departure followed during a walk-only journey or with a
  line chosen in the search is asked for too (the line closes); the box asked for follows where the vehicle is drawn
  (an old place kept it 84 km behind) and stays within the engine's limit when zoomed out (the stream restarted on
  every camera move); the placed marker checks tracking.ts's marker shows this very ride, and goes at once when
  another vehicle is followed; its badge tells operators apart. Held sideways: the low and middle sheet stay below
  the card, the hidden card is inert (focus was left on it), not while typing, "All journeys" opens raised, Change
  from under way and a replan bring the card back, a closed journey clears it.
- **Search for a kind of place** weighs how well known a place is: "zoo" gives Zoo Zürich first (it was an aviary,
  a clothes shop named Zooloose, a petting stall), "museum" the Landesmuseum, Naturhistorisches Museum and Focus Terra
  (a bike rental named Landesmuseum stood in for the museum). Pharmacies, supermarkets, toilets, cash machines and
  bakeries listed as before (compared over twelve searches before and after).
- Merged `zurich-stations-3d-8` (64 models); all five draw in headless Chrome without errors.
- APK in Drive: `santiago-t3-zurich-3d-20261210-0600-88746445.apk` (everything above).
- Claude's review of the search and the review fixes (one bug, two risks, a nit), all fixed: a church listed twice
  for "kirche" (the sources word kinds differently; now only a stop or a bike/car place is told apart from the place
  it is named after); a place the engine's search by kind found online gets its fame too; a followed vehicle gone
  from the answers is looked for where the trip says it is, not where it was last drawn; sideways, setting Home from
  Settings or a shared place lowers the raised sheet so the search field takes the focus. Checked in headless
  Chrome: kirche, church, museum, zoo, parking, bike rental; Set Home sideways and upright.
- **"parking" lists car parks**: it listed five bike racks within 90 m first. A kind named exactly by the words typed
  leaves out its close-up kinds (bike, EV, disabled parking) unless they are typed; "bike parking", "charging",
  "recycling", "toilet", "school" as before. search-eval: top 3 +2.5 over the baseline, 52 cases in, none out.
- **A tap in the middle of a stop's row picks the stop again** (it opened its departures): the finger-sized area of
  "Departures" under the name reached up to the row's middle in three of four stop rows. It now grows down and
  sideways only; a tap on or just under "Departures" still opens the board. The follow bench taps a row's name
  (`tools/perf/interaction.mjs`; on Windows run it with `SWGL=1`: its default GPU flags are the Mac's).
- Merged `main` (PR #229: the app, engine and deploy review fixes); clean. Following a journey costs what it cost on
  `main` (the follow bench, 4x CPU, two runs each: ~200 ms of script a second with a GPS fix each second, ~65 without).
- APK in Drive: `santiago-t3-zurich-3d-20261210-0652-012478aa.apk` (everything above, batch 9 included).
- **Android's "Remove animations"**: the menu's buttons no longer fan out with a bounce, the toast and the journey's
  pill no longer slide, the menu does not glide down on Start; they fade or appear (development.md).
- **After a place's card, a planned journey is shown on the map again**: the card's camera leaves its padding on the
  map (276 + 409 px of 838), MapLibre adds a fit's padding to it, and the journey's fit (198 + 443 more) did not fit,
  so the map stayed where it was ("Map cannot fit within canvas", found by collecting the console's warnings on a
  tour of the app). The fits now replace the map's padding instead of adding to it (`absolutePadding`, after the
  review below; first a helper that took the map's own off): the journey's, and the vehicle-following and line
  views' fits. Checked: both ends of the trip in the clear part of the map.
- Merged `zurich-stations-3d-9`. **Five more canton Zürich stations in 3D**: Rüschlikon, Andelfingen, Buchs-Dällikon,
  Winterthur Seen, Horgen Oberdorf; 69 detailed models now. Hinwil is left out: its island's main way in is an underpass
  whose ramps and stairs all lie under roofs, with no step count, so nothing measures its depth
  (docs/station3d-solid.md). Winterthur Seen has no exterior (swissBUILDINGS3D has no roof over its platforms). Worth
  checking on a phone: Rüschlikon's ramp beside the tracks up to Bahnhofstrasse (13-14 %), the path from
  Weingartenstrasse down to the underpass's west mouth (16 % in terrain, 12 % as drawn), the Pilgerweg pavement (OSM
  joined it to the rail tunnel; rejoined to Bahnhofstrasse's) and the 20 steps from Bahnhofstrasse (by their count the
  floor would be 0.6 m deeper than terrain reads); its south underpass, left out; Andelfingen's switchback ramp from Ob
  der Gass (7 and 9 %), its north ramp (12 %) and the 37 steps split at the landing with the bridge to platform 2 (the
  route from platform 1 to 2 crosses Landstrasse's level crossings); Buchs-Dällikon's ramps (11 %); Winterthur Seen's
  underpass floor, which rises westward by 1.1 m (OSM's incline on the indoor ramp, way 852425856, turned), its west
  switchback ramp (9 %) and the ramp along platform 2 (10 %); at Horgen Oberdorf whether platform 1 (ATLAS quay 2,
  beside a siding) can be entered from the station building's forecourt (OSM maps only the steps at its south end) and
  whether trains stop there, the 2 m path the model adds from the island's lift, the 43 steps inside the building at the
  footbridge's west end (drawn 3.9 m long) and the ramp in the island (8.4 %). OSM: Winterthur Seen's way 852425856
  carries `incline=up` against the terrain; Horgen Oberdorf's platform 1 is numbered 1 where ATLAS has 2.
- Merged `zurich-stations-3d-10` (Gemini 4 Neon in Antigravity). **Six more canton Zürich stations in 3D**: Hedingen,
  Urdorf, Illnau, Opfikon, Eglisau, Niederhasli; 75 detailed models now, none left out. Worth checking on a phone:
  Hedingen's repaired 2.4 m OSM gap linking the east ramp and Bahnhofplatz (`way 642533017`) onto platform 1
  (`node 1319198383`) and its south-east underpass (12.4 % east ramp; west stairwell cut unmeasured, depth taken from the
  open east mouth at 493.8 m); Urdorf's repaired 3.7 m OSM gap linking the south entrance (`node 998438884`) onto
  platform 1 (`node 11921915699`), its 10.2–10.4 % ramps, merged duplicate `step_count=30` on the split north stairs
  (`86039477`/`934977443`) and east kerb stairs `86039470` (tagged 12 steps for 0.9 m drop in 1.9 m); Illnau's repaired
  links across the open bus forecourt (`way 120104292`) between bus platform `710507838`, platform 1 and Stationsstrasse,
  and 5.9 m across 30 km/h Stationsstrasse (`6048888582` to `13595395238`); Opfikon's platform depth (6.7 m from open
  portals vs 47 steps on the south stairs = 8.0 m at 17 cm/step) and the two north bus stop edges on Schaffhauserstrasse
  (both carrying bearing 0 in ATLAS); Eglisau's island ramp (12.7 %), the 7.6 m tunnel portal continuation (`way 175935757`
  at 11.6 % from the open ramp mouth at 387.3 m down to 386.4 m) and its station forecourt roads (`97597438`/`97597436`);
  Niederhasli's middle ramps (10.3 % north, 8–10 % south, converted from `highway=cycleway`), the station forecourt and
  bus-bay pavement links, and the OSM `uic_ref` typo on `railway=halt` node `984028481` (`8590723` instead of `8503314`).
- Merging batches 9 and 10 (both made from the same commit): the generated indexes (`stations3d/index.js`,
  `solid-index.js`, `exterior/index.json`, `layouts/index.js`, `layouts/85022.json`) merged as JSON, three ways; each
  batch's block of `tools/build_station3d.py`, the route samples and the data README kept one after the other. The
  README names the count of 3D stations instead of all 75 (AGENTS.md: keep it short). `tools/test_station_ghosts.mts`'s
  guard on all the stations' glass parts together goes from 150 to 200 kB (75 stations: 150.5 kB; the page fetches each
  station's own, the median 0.6 kB). check 6/6, tests 64/64, station routes 583/0, all eleven new stations draw.
- APK in Drive: `santiago-t3-zurich-3d-20261210-0715-82bcca53.apk` (everything above: 75 detailed 3D stations, the
  journey framed after a place card, "Remove animations").
- Merged `zurich-stations-3d-11` (Gemini 4 Neon in Antigravity). **Three more canton Zürich stations in 3D**: Uerikon, Urdorf Weihermatt,
  Elgg; 78 detailed models now (counted from `stations3d/*.solid.js`). Three left out: **Mettmenstetten** (1,900/day) and
  **Embrach-Rorbas** (1,800/day) are single side platforms at street level with their bus stops beside them and no
  underpass or footbridge (nothing to cross); **Winterthur Grüze** (1,900/day) is left out because the new
  Leonie-Moser-Brücke (*Querung Grüze*, opening 13 December 2026, spanning both island platforms 4/5 and 6/7 with four
  lifts, four staircases and bus platforms A–D, where ATLAS `8595912` already places two bus edges) has no measured deck
  height — no `step_count` in OSM, omitted from swissALTI3D, and not yet in swissBUILDINGS3D (`docs/station3d-solid.md`).
  Worth checking on a phone:
  - **Uerikon**: underpass depth (−4.1 m, 422.4 m) measured only at the open south mouth (north and island approaches lie
    under canopies, no OSM step counts), north switchback ramp (11.5–11.6 %, split at its mid-landing where the covered
    east steps meet it), and the bus loop / forecourt (`way 397468564`, `highway=service` made walkable).
  - **Urdorf Weihermatt**: west 38-step stairs up to platform 2 (`way 83019634`: terrain reads 5.9 m vs 6.46 m at
    17 cm/step, 0.56 m disagreement; terrain taken; OSM tags `incline=down` backwards), south 10 steps on platform 1
    (`way 45020877`: OSM tags `incline=up` backwards; terrain falls 1.1 m vs 1.7 m at 17 cm/step), bus platform
    `way 85985744` linked 7.5 m across the pavement to Uitikonerstrasse (`node 283803393`), south step-free way to
    platform 2 via `way 38914004` (`highway=service` made walkable, 6 %) and the 30 m south ramp `way 83019624` (6 % in
    model, 9 % in terrain), and the 3.5 m southwards slope along both platforms drawn flat.
  - **Elgg**: underpass depth (−3.9 m, 503.5 m) measured at the open north mouth (503.5 m) and the open south-east
    cutting ramp (507.1 → 504.3 m at 11–12 %, continuing 10.5 m at 8 % to 503.5 m; no OSM step counts), island ramp
    (11 %), platform 1 bare-line footway and 3.1 m forecourt link from `node 3257412382` (no SBB BehiG kerb on track 1:
    check whether passenger trains use platform 1), the two west-facing bus bays on `way 688434582`, and the eastern
    Bergstrasse road bridge left out.
- APK in Drive: `santiago-t3-zurich-3d-20261210-0746-b418bfee.apk` (78 detailed 3D stations). Live vehicles on the map
  (pan, zoom, hidden and shown again): no console warnings or errors.
- Merged batch 12 (`zurich-stations-3d-12`). **Four more canton Zürich stations in 3D**: Marthalen, Rafz, Zollikon,
  Hüntwangen-Wil; 82 detailed models now (counted from `stations3d/*.solid.js`). Hüntwangen-Wil has no exterior file
  (no swissBUILDINGS3D structure overlaps its platform). Two left out: **Kempten** (1,700/day) is a single side platform
  at street level beside Stationsstrasse and bus stop `8507908`, with no underpass or footbridge (nothing to cross);
  **Pfungen** (1,700/day) is left out because its sole platform-to-platform underpass (2023–2024 BehiG rebuild) has no
  OSM `step_count` or `level=*` (and `fixme=verlauf` on north stairs `way 1365576691`), and swissALTI3D still reads flat
  pre-rebuild ground (411.7–412.4 m) everywhere across its ramps and mouths (`docs/station3d-solid.md`). Worth checking
  on a phone:
  - **Marthalen**: platform footways `ways 313881363` and `313881368` (OSM carries `access=no` alongside `foot=yes`,
    cleared), Ruedelfingerstrasse under the north railway bridge (drawn flat at level −1 vs actual 406.4–407.8 m dip
    under the bridge), and the two open ramps (8.3 % east, 7.7 % west).
  - **Rafz**: north ramp slope (9.7 % real from bus footpath 423.1 m vs 13.1 % drawn with street snapped to level 0),
    covered island ramp (`way 916940755`, 31.4 m, 12.1 %, under an unmapped OSM island canopy confirmed by AV), repaired
    6.9 m bus-lane crossing (`node 4414271617` onto `way 695994909`) and walkable forecourt service roads (`ways
    443909109` and `687379310`), and one narrow-platform walk edge `station3d_clear.py` left crossing the island ramp
    well.
  - **Zollikon**: step-free route from the Bahnhofstrasse bus stops via the north forecourt ramp (`way 803279759`,
    5–8.5 %), sett-paved forecourt (`way 946785306`), Annastrasse east ramp (`way 803279746`, 6.7 %) and 33 m island
    ramp (`way 1436117813`, 12.4 %); `way 70521999`'s backwards `incline=up` in OSM (flipped); the steep 47 m south path
    `way 736757662` (17.4 %, flagged not wheelchair-accessible); the 8.5 m sidewalk stretch between the 9-step and
    12-step stairs (drawn 13.9 % vs 5.9 % real with the south bus stop snapped to level 0); and east bus platform
    `way 1120779650` (`fixme=survey position`, no `highway=platform` in OSM).
  - **Hüntwangen-Wil**: underpass depth (−4.2 m, 389.6 m) measured from the open east mouth and linear ramp slopes (no
    OSM step counts; west stairs `way 639096884` lie under canopy `way 548105126`), the island's ~1.5 m northwards slope
    drawn flat, the 11.2 % open east ramp (`way 790982217`), and the unnumbered Signalstrasse east bus edge (`8576290`
    at `(-15, -126)`, 3 m off the street path; OSM also maps an unused bus stop node `6775118932` on Bahnhofstrasse
    west).
- APK in Drive: `santiago-t3-zurich-3d-20261210-0822-8db31a6e.apk` (82 detailed 3D stations). All four new stations
  draw in the 3D view; check 6/6, tests 64/64, station routes 639/0.
- **Offline** (checked in headless Chrome with the network cut): planning and departure boards already said "No
  connection" with Try again, and filled in once online. Two gaps fixed:
  - Search: a list of the app's own places alone (stops and addresses come from the engine and swisstopo, both
    online) now ends with "No connection: stops and addresses show once you’re online." (TalkBack hears it after the
    count), and the list refills by itself once online.
  - A trip under way: the header says "No connection · last live update 09:28" (or "Last live update 09:28" once
    two answers are missed while online), the lock-screen notification says the same, and the live times are asked
    again the moment the phone is online.
- **Departure boards keep up to date**: an open card asks again every 30 s (and when the app comes back to the
  front or online), so departures that left go; offline it says "No connection · departures as of 09:41".
- **Search with the keyboard up (the Android app)**: the keyboard resizes the app's page, so the list's cap of half
  the screen became half of what the keyboard leaves (about 3 rows, empty map below). Now about 6 rows, down to the
  keyboard (`--fullh`). Chrome unchanged.
- Split screen (a window 380 px tall): the trip list showed no journey until the sheet was pulled up (the search card
  and the list's own rows filled the room). Now the list opens raised over the search card, as held sideways, and the
  map's buttons step aside with the card: three journeys at 411 × 380.
- **Where a trip starts without a position**: before the first fix of a visit (the app opened by a shortcut or a
  shared place) it waits for it, 5 s at most ("Finding where you are…"). With location off, the map's centre was the
  app's default view, Bern, so a place shared in Zürich got a trip from Bern; now the sheet asks "Where are you
  starting from?" (the map on the destination, the start's field focused) while the centre is no place of yours.
  Location refused at start no longer gives the iPhone's Safari advice on Android.
- **Gemini review of tonight's changes** (offline notes, keyboard, fit padding, reduced motion): all six findings
  fixed except one that was already handled (the low sheet re-placed as its header grows: a ResizeObserver). The
  engine is no longer kept "down" after an offline search once the phone is online; `searchState.partial` reset
  everywhere; "Last live update" only for trips with live data and not during a poll just asked; `--fullh` kept per
  width and only for typing fields; Remove animations now covers the menu's closing, the time and place sheets, the
  event page and cards, the position ring; fits use MapLibre's `absolutePadding`.
- APK in Drive: `santiago-t3-zurich-3d-20261210-0906-a68f9647.apk` (84 detailed 3D stations, the offline notes,
  board refresh, keyboard list, trip start and the review fixes). Plan → journey → Start → Back, portrait and sideways:
  as before.
- Merged batch 13 (`zurich-stations-3d-13`). **Two more canton Zürich stations in 3D**: Küsnacht Goldbach, Henggart; 84 detailed
  models now (counted from `stations3d/*.solid.js`). Küsnacht Goldbach has no exterior file (no swissBUILDINGS3D
  structure overlaps its platforms). Four left out: **Kollbrunn** (1,700/day) and **Niederweningen** (1,500/day) are
  single side platforms at street level beside their bus stops (`8573538` and `8572586`) with no underpass or
  footbridge (nothing to cross; Niederweningen's `tunnel=yes` way `893618593` is a flat 9.2 m ground-level building
  passage); **Oberrieden Dorf** (1,600/day) is left out because its main north underpass (ways `111825741` and
  `639321810`) has zero OSM step counts across all five stairs and lies covered under roof `841767825` and the Max Vogt
  station building `93950575` with no open floor-level mouth, and the station is mid-rebuild under BehiG (May
  2026–2029, provisional Haldenstrasse ramp, `fixme=resurvey` on four OSM ways); **Oberrieden** (1,500/day) is left out
  because its sole cross-track underpass (`way 96837180`) has no OSM step counts on either covered platform staircase
  (`639321895`/`639321896`) or west spiral ramp (`96837179`), while its open east cutting (`way 687727762`, 22.5 m east
  of platform 2's stairs) reads 421.7 m while still descending at 5.7 % — only 2.3 m below the rails — leaving the true
  depth under the tracks unmeasured and flipping the ~28 m west spiral ramp between 9 % and ~13.7 %
  (`docs/station3d-solid.md`). Worth checking on a phone:
  - **Küsnacht Goldbach**: north 50-step stairs `way 639307497` (50 steps = 8.5 m at 17 cm/step vs 5.9 m in terrain,
    2.6 m disagreement; terrain taken), dropped 0.36 m-wide 18.8 % concrete bicycle/stroller channel `way 639307499`,
    ~2 m northwards platform slope drawn flat (making south-east ramp `way 50656237` 15.4 % drawn vs 12.5 % real),
    walkable Schiffliweg east service stub `way 50655990`, and step-free routes onto platform 2 via Kusenstrasse and
    the Schiffliweg/Boglerenstrasse ramps.
  - **Henggart**: re-anchored cross-tunnel `way 620327156` (shifted 4.6 m north to true bottom nodes `6022536671` and
    `6022536666` matching AV `Tunnel_Unterfuehrung_Galerie`), fixed OSM swapped `step_count=8`/`19` on east south stairs
    `ways 620327154` and `639096846`, detached ground-level Alte Andelfingerstrasse path `way 511291719` from the
    sunken west ramp turn and linked it 6.3 m flat to platform 1 entry `6022536674`, and 5.7 m crossing connecting bus
    island platform `way 502363045` to Oberwilerstrasse across the `foot=yes` bus-loop entry.
- **Claude's review of the board refresh and the trip start**: all six findings fixed.
  - While "Where from?" is asked or the first fix waited for, the trip keeps no start, so a reload, Back, another
    time or ⇅ no longer plans from Bern; ⇅ then makes the destination the start and asks where to.
  - The board's refresh redraws only the rows that changed; focus stays on its departure, and the card is fitted again.
  - The journey's map padding goes when the trip or a line's vehicles close (`dropPadding()`), without moving the map.
  Checked headless: ask → another time → reload → ⇅; board rows kept across a refresh; padding after a trip; plan →
  journey → Start → Back, portrait and sideways.
- **Split screen** and **the board card**: the trip list opens raised over the search card in half of a split screen
  (three journeys at 411 × 380, none before), and a stop's card is 320 px wide ("Zürich Flughafen" fits at 360 px).
- Merged batch 14 (`zurich-stations-3d-14`). **Four more canton Zürich stations in 3D**: Niederglatt ZH, Otelfingen, Seuzach,
  Knonau; 88 detailed models now (counted from `stations3d/*.solid.js`). All four have swissBUILDINGS3D exteriors. Two
  left out: **Turbenthal** (1,400/day) is a single side platform at street level directly beside the station building,
  Bahnhofplatz and bus bays `8573519`, with no underpass or footbridge (nothing to cross); **Kloten Balsberg**
  (1,300/day) is left out because of active `Doppelspurausbau Opfikon–Kloten` construction (track 2 `start_date=2026`,
  platform 1 underpass stairs `way 346967076` tagged `access=no`), an unmeasured post-swissALTI3D underpass extension
  and uncounted platform 2 stairs (`way 639113564`; terrain still reads pre-rebuild embankment at node `1206072704`),
  and the unmeasured Glattalbahn *Balsberg-Viadukt* (`8587799`, `layer=2`, six uncounted staircases, omitted from
  swissALTI3D and swissBUILDINGS3D) (`docs/station3d-solid.md`). Worth checking on a phone:
  - **Niederglatt ZH**: repaired 10.3 m forecourt link from bus stop `8510952` / walkable service lane `way 639324680`
    to the dead-end top of west ramp `way 639324685` (`node 6024428241`), and the 12.3 % east cutting ramp of the north
    underpass up to Südstrasse (`way 31899602`, 12.8 % drawn).
  - **Otelfingen**: direct 8.6 m link across the open bus bay from walkable service loop `way 113728757` (`node
    1064853771`) onto `bus_stop` node `7074720029` on platform 1's north edge under the shared canopy.
  - **Seuzach**: north-east 38-step stairs `way 116582451` (38 steps = 6.46 m at 17 cm/step vs 5.80 m in swisstopo
    terrain, **0.66 m disagreement**; terrain taken and way split at platform 2 junction `1313973617`), and the 6.4 m
    link from isolated south-east bus bay platform `way 315997018` onto platform 1 under the shared canopy.
  - **Knonau**: fixed OSM `level=-1` → `-1;0` tags on the three uncounted underpass staircases (`ways 132039562`,
    `132039563`, `414784000`) and open platform 2 ramp (`way 414784001`, 10.3 %), the 11.8 % east cutting ramp up to
    Zürichstrasse (`way 25118285`, 12.2 % drawn), and bus-stop sidewalk placement on Chamstrasse (`8583364`).
- APK in Drive: `santiago-t3-zurich-3d-20261210-0944-031407be.apk` (88 detailed 3D stations, the review fixes, split
  screen, the wider board card). Same debug key: it updates the installed app and keeps its data.
- Merged batch 15 (`zurich-stations-3d-15`; made before batch 14 was merged, so the indexes were merged by key and
  the counts recomputed). **Three more canton Zürich stations in 3D**: Steinmaur, Winkel am Zürichsee,
  Winterthur Wallrüti; 91 detailed models now with batch 14 (counted from `stations3d/*.solid.js`). Steinmaur and Winterthur Wallrüti
  have no exterior file (no swissBUILDINGS3D structure overlaps their platforms). Three left out: **Rickenbach-Attikon**
  (1,300/day) is left out because its sole way onto island platform 2/3 (`rel 9200206`) is a single covered underpass
  (`way 143860217`) with two covered ramps (`way 143860214`, 35.3 m under roof `1154717591`; `way 852656167`, 25.4 m
  under roof `143860797` and building `1154717592`), zero stairs/step counts and completely flat swissALTI3D terrain
  (471.7–472.2 m everywhere across the 50 m × 38 m grid vs platform 472.0–472.2 m), where guessing depth would flip the
  25.4 m north ramp between step-free and not step-free (`docs/station3d-solid.md`); **Schöfflisdorf-Oberweningen**
  (1,300/day) and **Wald ZH** (1,300/day) are single side platforms at street level directly beside their bus stops
  (`8587321` and `8573586`) with no underpass or footbridge (nothing to cross; Wald ZH's railway bridge `way 38481327`
  over Laupenstrasse lies 100 m south-west past the platform end and serves no platform access). Worth checking on a
  phone:
  - **Steinmaur**: west bus-bay stairs `way 438118540` (2.80 m terrain drop matching two AV `wichtige_Treppe` flights vs
    OSM `step_count=9` = 1.53 m, 1.27 m disagreement; terrain taken), repaired 1.5 m kerb link onto isolated east bus
    platform `way 708437245`, 16 m south Burgweg pedestrian link to Bahnhofstrasse, 8.8 m north Burgweg link to
    Stationsstrasse, and walkable forecourt service driveways `ways 432737169` and `1190356778`.
  - **Winkel am Zürichsee**: added level −2 sidewalks along `highway=primary` Seestrasse (`way 95160707`, tagged
    `sidewalk=both` without separate ways) so bus stops transfer via Seestrasse underpass `way 1326222949`, steep west
    Islersteig ramp segment (`12270666022` to `5736259759`: 14.4 % real / 16.6 % drawn) and west Seestrasse underpass
    ramp (`way 1326222948`: 13.5 % real / 14.9 % drawn), and AV-confirmed steps on east and west Islersteig (`ways
    38978999` and `115548955`).
  - **Winterthur Wallrüti**: Stofflerenweg underpass depth (−3.8 m, 454.4 m, measured from both open portals at 454.5 m
    west and 454.3–454.4 m east; no OSM step count on platform stairs `way 116236423`), ~2.4 m north-to-south platform
    slope drawn flat, and step-free east-side route via the underpass, west cutting sidewalk (`way 700158699`,
    7.8–7.9 %) and Guggenbühlstrasse zebra crossings.
- Merged batch 16 (`zurich-stations-3d-16`; made before batch 15 was merged, so the indexes were merged by key and the
  counts recomputed). **Five more canton Zürich stations in 3D**: Glattfelden, Winterthur Hegi, Samstagern, Feldbach,
  Au ZH; 96 detailed models now with batch 15 (counted from `stations3d/*.solid.js`). All five have swissBUILDINGS3D
  exteriors. One left out: **Hettlingen** (1,100/day) is left out because its sole cross-track underpass (`way
  642561724`) has zero OSM step counts across all three staircases (`ways 639096861`, `639096855`, `639096856`, all
  mistagged `level=1`) and both ramps (`ways 642561721` 39.9 m and `642561722` 34.4 m) plus all three staircases sit
  completely inside platform roofs `116965821` and `116965822` (AV `Unterstand`), where swissALTI3D reads flat
  425.6–425.8 m along both ramp centerlines with no open mouth (`docs/station3d-solid.md`). Worth checking on a phone:
  - **Glattfelden**: open underpass depth (−3.9 m, 406.2 m) measured at both open ends (west 406.0 m, east portal
    406.5 m → open east landing 407.0 m), repaired `level=-1` → `-0.79;0` on east stairs `way 26561021`, island ramp
    `way 639089002` (35.6 m, 11.0 %), open east ramp `way 743320107` (9.1 % real / 10.4 % drawn), island 1/2 P 20 low
    kerbs (ends dipping 0.6–0.9 m, drawn flat), and bus platform `way 718934225` sidewalk link (`8575955`).
  - **Winterthur Hegi**: south 23-step stairs `way 835336369` (23 steps = 3.91 m at 17 cm/step vs 3.10 m between stair
    endpoints in swisstopo terrain, **0.81 m disagreement**; terrain taken at −1 to −0.20 = 3.5 m), Ohrbühlstrasse
    underpass `way 51723194` converted from `highway=cycleway`, cleared `oneway=yes` on St. Gallerstrasse south
    sidewalk `way 695869589`, ~1.2 m eastwards platform slope drawn flat, and long ramps up to platforms 1 (7.0 % +
    6.4 %) and 2 (`way 261777482`, 5.1 % real / 6.2 % drawn).
  - **Samstagern**: AV-repaired 34.1 m island ramp extending OSM's truncated 11.1 m `way 153854447` along AV `Mauer`
    walls to `(10.3, -8.4)` (10.3 %, linked onto both halves of island 2/3), north switchback ramp `way 434579863`
    (11.4 % real / 12.5 % drawn; AV `Mauer` walls trace 35 m → ~9.2 % real), bare-line platform 1 (`way 122024152`,
    P 25 kerb, added footway + 3.4 m forecourt link), and walkable Stationsstrasse plus south-east bus turnaround bay
    `way 30119094` (`8576126`).
  - **Feldbach**: underpass depth (−4.0 m, 422.6 m) where three swisstopo terrain profiles converge within 0.2 m,
    repaired `level=-1` → `-1;0` on both underpass staircases (`ways 639073953`, `639073954`) and platform 3 ramp
    (`way 120187971`, 13.3 % drawn), open platform 2 ramp (`way 120187964`, 11.6 % drawn), bare-line platform 2
    (`way 114315574`, added footway + 2.8 m east stairs link), cleared `access=no`/`oneway` on bus bay lane
    `way 760134369` and added 3.6 m Bahnhofstrasse crossing onto sidewalk `way 1186318382`, plus Rütigass bridge (+6.0 m)
    stairs and Alte Rütigass/Rütigass step-free loop.
  - **Au ZH**: covered 26-step island stairs `way 49991781` (26 steps = 4.42 m → 406.13 m at 17 cm/step vs 406.9 m flat
    open lake portal in swisstopo terrain, **0.77 m disagreement**; open terrain 406.9 m = −3.6 m taken), steep
    Bahnhofplatz ramp `way 49991789` (16.0 % real along 17.5 m AV `Mauer` slot / 12.5 % drawn; OSM warns "sehr steil"),
    steep south ramp `way 290448187` (16.1 % real along 19.9 m AV slot vs OSM `incline=10%` / 12.1 % drawn), lake ramp
    `way 49991788` (14.5 % real / 11.9 % drawn), repaired island lift `node 12157691817` (`layer=-1,0` / `fee=yes` →
    `level=-1;0` plus 4.6 m level −1 corridor from `node 635034160`), and 1.1 m southbound bus bay sidewalk link
    (`way 149140224` onto `way 702437694`).

- **UX audit fixes** (a visual audit of the phone flows by Gemini; each fix checked headless at 360–411 px):
  - Back (or Stop) from a departure followed from a board returns to that board, where it was.
  - "Bellevue" in Zürich finds "Zürich, Bellevue" first: an exact name far away no longer beats a close one.
  - The action bar's Ticket fits at 411 px and becomes an icon beside the fare at 360 px; the distance beside
    "Departures" in a result row stays whole.
  - ↱ with a place's card open plans the way there, as the card's Directions does.
  - Settings: the header with its × stays at the top while scrolling; Stairs and access and Hills have icons.
  - Rows that scroll sideways (place card actions and photos, the board's nearby stops, saved chips, coach order)
    fade at an edge with more beyond.
  - 44 px tap areas: the saved places' Set/Change/Remove, the steppers, the category chips, the board's buttons and
    the small pills (Stop following, Try again, Replan).
  - The stand card says "Then stops at" before you board (it said "Next stop").
  - A code review of these (Claude) found seven slips, all fixed: the Language and Add-ons pages had slid under the
    sticky Settings header; a tap on the map lost the hidden board, another stop's board went under the following;
    ↱ kept its old name with a card open; much larger text cut the Settings choices short. Result rows wrap their
    name and put "Departures" on a line of its own from 115 % text. Checked on the Android 16 emulator: the APK
    updates in place with its data, ↱, Back to the board, pinch without turning, and 1.35× text.
  - Left as they are: white text on line badges at 3:1 or more (the operators' own colours), the board's rows at
    40 px (full width), a journey opening low (by design).
- APK in Drive: `santiago-t3-zurich-3d-20261210-1036-2c56af39.apk` (96 detailed 3D stations, the UX audit fixes).
  Same debug key: it updates the installed app and keeps its data.
- Merged batch 17 (`zurich-stations-3d-17`; made before batch 16 was merged, so the indexes were merged by key and the
  counts recomputed). **Six more canton Zürich stations in 3D**: Sennhof-Kyburg, Wiesendangen, Niederweningen Dorf,
  Rikon, Dachsen, Burghalden; 102 detailed models now with batch 16 (counted from `stations3d/*.solid.js`). None
  left out: all six have cross-track underpasses with measured depths. Wiesendangen and Burghalden have swissBUILDINGS3D
  exteriors; Sennhof-Kyburg, Niederweningen Dorf, Rikon and Dachsen have no exterior file (no swissBUILDINGS3D structure
  overlaps their platforms). Worth checking on a phone:
  - **Sennhof-Kyburg**: Oberzelgweg stairs `way 947204736` (2.50 m linear terrain rise vs OSM `step_count=10` = 1.70 m,
    0.80 m disagreement; terrain taken), walkable station forecourt service alley (`way 587159034`), parking aisle
    (`way 28529073`) and northern Oberzelgweg service lane (`way 611018315`), and bus stop `8508011` on Tösstalstrasse's
    sidewalks (−1).
  - **Wiesendangen**: combined 33.2 m island ramp (`ways 638256327` + `757798150`, 13.0 %; omitted shared inner-hole
    nodes `7077115807`/`7077115809`), walkable NW P+R parking aisle (`way 81043674`) connecting north to Alte
    Frauenfelderstrasse, and bus stop `8576227` at the NW underpass mouth.
  - **Niederweningen Dorf**: west underpass stairs `ways 23218924` (14.8 m) and `449131150` (12.1 m), where OSM tags
    `step_count=28` (4.76 m) on both halves against 3.05 m south / 2.75 m north in open cutting terrain (1.71–2.01 m
    disagreement; likely 14 + 14 steps copied onto both halves when split in 2016; terrain floor 449.55 m taken) and
    `ramp:wheelchair=yes` on those 21–23 % stairs (runnels, kept as stairs).
  - **Rikon**: OSM topology repair detaching forecourt footpath `way 639112534` from underpass node `6022652322` onto
    platform 1 corner `6204993005` (1.4 m away; terrain 513.0 → 512.1 m clear of AV tunnel/stairs), extended
    Tösstalstrasse north sidewalk to northbound bus edge `(−1.9, 45.3)` plus 4.3 m south bus-bay stub for `8580793`
    (OSM `node 7114575116` also carries a `fixme` on stop position), and walkable barrier-controlled NW/SE level
    crossings (`ways 230516308` and `921628282`).
  - **Dachsen**: Hindergartenstrasse road-and-sidewalk underpass (`way 86300409`, `sidewalk=right`, marked walkable;
    7.0 % rising to 9.1 % east cutting), flipped `incline=down → up` on west 15-step stairs `way 481381339`, fixed
    `level=1 → 0` on platform 1's 0.3 m kerb steps (`ways 642485731`–`732`), walkable forecourt turnaround service
    roads (`ways 944545926`–`927`, `952007234`) and short Dorfstrasse link (`way 40122803`) to the third bus edge of
    `8573455`.
  - **Burghalden**: steep combined 31.9 m platform 1 ramp (`ways 153663758` + `44786588`, 15.4 % drawn / 14.1 % to
    529.5 m; lift `node 12233585108` sits beside it), walkable 12.9 % west Haberächerliweg ramp (`way 25797387`) up to
    Burghaldenstrasse, and AV Kanton Zürich surveyed `Bahnsteig` polygons paired with OSM platform lines (`ways
    121900468` and `121900465`).
- APK in Drive: `santiago-t3-zurich-3d-20261210-1055-589b7853.apk` (102 detailed 3D stations, the review fixes).
  Same debug key: it updates the installed app and keeps its data. Checked on the Android 16 emulator at 1.35× text:
  result rows and Settings read whole.
- The second visual UX audit (Gemini): all ten findings fixed and checked headless at 360×740, 411×860 and sideways:
  - Already on board: Back goes back to the card's question; which way a vehicle goes is said shorter and may wrap.
  - A list to arrive by a time shows the journey chosen for it, the sheet raised where it is further down.
  - 3D view: floors, steps and list 44 px; the standalone page dims disabled buttons, wraps at 360 px, shrinks sideways.
  - Journeys: Earlier/Later, Start, ticket, 3D view and folds 44 px; the time picker's tabs 44 px, a centred card sideways.
  - Language page: the search seals the top, 44 px; no stray hairline in a search; right-to-left names line up.
  - Add-ons: About and Remove 44 px with no tap area over the next row; Get and switches 44 px; "Events on the map".
  - Intro: a list with more below fades into the buttons; the heading higher on a phone.
- **3D view: Find your way.** Without a journey the card lists the station's platforms (tiles), tram and bus stops,
  services (the nearest toilets, tickets…) and ways out, from where you are, an entrance or a platform. A pick draws
  the way; "Other way" and Back go back to the choice. Checked headless at Stadelhofen and Zürich HB.
- On the emulator at 135 % text: results, the departure board and the 3D view read whole. The 3D view's "far from the
  station" ring was invisible on the light card: now grey. The 3D sheet's grip is 44 px to tap.
- APK in Drive: `santiago-t3-zurich-3d-20261210-1135-3c9aa2f9.apk` (the audit fixes; not yet Find your way).
- **Claude's review of Find your way** (8 findings, all fixed): Back and Escape with a way picked go back to the
  choice; one tile per tram or bus stop, to its nearest pole; the floors follow the way; places closed only later are
  shown; the choice only where the board opens the view; focus kept; where you are as the default.
- APK in Drive: `santiago-t3-zurich-3d-20261210-1203-30b81793.apk` (Find your way with the review fixes). On the
  Android 16 emulator: Stadelhofen's board, 3D view, platform 2, Other way, Back to the board. The emulator must run
  on the PC's GPU (`emulator -avd Pixel_Android16 -gpu host`): its software renderer (lavapipe) ends the whole emulator
  as soon as the 3D view draws a way (no empty draws; not the instanced arrows; the route code is as on `main`).

- **The 3D view from a whole station's board** (the search's "Departures") opens on Find your way, from where you
  are: near the station it drew a way to the middle of its platforms, "the destination".
- **The third visual UX audit** (Gemini; place cards, saved places, search, the menu, boards, following, sharing): 11
  findings, fixed and checked headless at 360×740, 411×860 and 860×411:
  - a raised place card's × took the location button's tap; a card by itself floats its × over the photo, and
    the photo shrinks on short screens (Directions was below a 740 px screen's edge);
  - sideways, a board opened beside an open journey (it opened under it), a flight from another town jumps;
  - ↖ on an address keeps its town: "Bahnhofstrasse" ↖ then "10" finds 8001 Zürich's first, also from Bern;
  - result names in two lines and "Departures" on its own line up to 400 px; a long saved name keeps its row;
  - 44 px: the card's hours and links, the pill's times and ‹, Views, Show more, the pin menu, Clear, the chips;
  - a changed platform readable in dark mode; the toast at the bottom while searching or with the menu open;
  - **Stop** in the journey's bar while following (only Back and × left it); Share no longer stuck.
  - Left as they are: line badges' operator colours, board rows and journey steps at 36–40 px (full width).
  Being reviewed (Claude).
- Merged batch 18 (`zurich-stations-3d-18`; made before batch 17 was merged, so the indexes were merged by key and the
  counts recomputed). **Four more canton Zürich stations in 3D**: Kemptthal, Aathal, Otelfingen Golfpark, Winterthur
  Töss; 106 detailed models now with batch 17 (counted from
  `stations3d/*.solid.js`). Aathal and Otelfingen Golfpark have swissBUILDINGS3D exteriors; Kemptthal and Winterthur
  Töss have no exterior file (no swissBUILDINGS3D structure overlaps Kemptthal's rebuilt platform or Winterthur Töss's
  platforms, whose historic station buildings sit north of track 2 beside Stationsstrasse). Two left out: **Winterthur
  Wülflingen** (830/day) is a single side platform 1 (`way 118298200`, BehiG P 55, 421.9–422.2 m) at street level
  directly beside station building `way 28249706` and bus stop `8590921` (`way 195384273`, 421.8–422.1 m), with no
  underpass or footbridge (nothing to cross; Wieshofstrasse bridge lies 230 m south-east past the platform); **Bauma**
  (770/day) is completely single-level at street grade (639.3–639.9 m), where side platform 1 (`way 236295755`) and the
  bay-track platform (`way 236295756`, under *Historische Bahnhofshalle* `way 369086087`) meet at grade behind the west
  buffer stops (`ways 642113482` and `1531375758`, plus 3-step kerb stair `way 638976932`) directly beside bus stop
  `8573278` (`way 667259371`), with no underpass, footbridge or tracks to cross (`docs/station3d-solid.md`). Worth
  checking on a phone:
  - **Kemptthal**: rebuilt 2023–2024 underpass depth (−4.7 m, 465.2 m) from OSM's 27-step island stairs (`way 75919622`,
    OSM `level=-1` fixed to `-1;0`) and 25-step west stairs (`way 1366696485`), which agree within 0.36 m while
    swissALTI3D and AV Kanton Zürich both predate the rebuild; cleared stale pre-rebuild `wheelchair=no` on island
    platform `rel 9082750`; Winterthurerstrasse south 12-step stairs `way 910348093` (2.04 m at 17 cm/step vs 1.50 m
    from the 469.6 m wall-base terrain reading, 0.54 m difference / 1.90 m from the flat 469.2 m forecourt); and bus
    forecourt stops `8575944` snapped 0.7 m to level 0.
  - **Aathal**: bus stop `8595395` (`Aathal, Bahnhof`) mismatch omitted — ATLAS places its edges 200–229 m east on
    Zürichstrasse (beside `8510933` `Aathal, Zürichstrasse`) whereas OSM places `node 6552800087` on the station
    forecourt; steep Gstalderstrasse bridge NE `sidewalk=right` (14.0 % on `way 127456460`) and SE three-flight stairs
    `way 641885746` (OSM `level=1` fixed to `0;1`, +8.2 m interpolated between 512.0 m NE and 518.2 m SW abutments);
    covered east ramp `way 638252431` (11.8 % real / 13.5 % drawn) and island ramp `way 638252427` (13.0 %); and ~1.7 m
    NW-to-SE platform slope drawn flat.
  - **Otelfingen Golfpark**: added 11.9 m flat pedestrian link across the Golfpark parking-lot edge (`nodes
    9308315228–9308315229`) connecting both north underpass approaches so south Golfpark reaches platform 1 step-free;
    ~2.1 m west-to-east platform slope drawn flat; and bus stop `8510954` (`Otelfingen, Industrie/Golfpark`) omitted
    167 m north on Industriestrasse.
  - **Winterthur Töss**: skipped ATLAS edge `1` (`-37.6, 0.0`) on unelectrified yard siding `way 79581998`; unbarriered
    level pedestrian track crossings onto low-kerb platforms 2–4 (BehiG P 20–P 35; OSM station node tags
    `wheelchair=no`); stairs-only cross-track underpass (−3.8 m, 431.3 m from 27 + 6 south steps corroborated to 0.02 m
    by open mid-landing terrain); walkable Stationsstrasse service alleys `ways 1227971841` and `4249676`; and the three
    widely separated ATLAS edges of bus stop `8590920` (Stationsstrasse north, Freiestrasse south, Freiestrasse east;
    OSM maps no `bus_stop` nodes here).
- Merged batch 19 (`zurich-stations-3d-19`; made before batches 17 and 18 were merged, so the indexes were merged by
  key and the counts recomputed). **Three more canton Zürich stations in 3D**: Räterschen, Rämismühle-Zell,
  Stammheim; 109 detailed models now with batches 17 and 18 (counted from `stations3d/*.solid.js`). None of the three has a swissBUILDINGS3D
  exterior (no qualifying structure overlaps their platforms). Three left out (`docs/station3d-solid.md`):
  - **Schloss Laufen am Rheinfall** (730/day): single side platform 1 (`way 116949112`) on a single track clinging to
    the Rhine cliff with nothing to cross (no second platform, underpass or cross-track footbridge); nearest bus stop
    `8582052` (161 m away, +20 m up) is tagged `disused:highway=bus_stop`, both panoramic cliff lifts (`nodes
    6939234993` and `7058287989`) carry `access=customers` with no `level=*`, and the cliffside viewing-platform bridges
    and trail stairs carry `note=Zutritt nur nach Kauf eines Tickets` with no step counts or levels.
  - **Wila** (720/day): central covered pedestrian underpass (`way 638256000`) linking side platforms 1 and 2 has zero
    OSM step counts on both covered staircases (`ways 638256001` and `638256002`), which sit completely inside platform
    roofs `662907775` and `662907776` (AV `Unterstand`), where swissALTI3D reads flat 568.9–569.9 m across the entire
    28 m × 24 m box with no open floor-level mouth (omitting the central underpass would detour every transfer around
    Tablatstrasse's level crossing).
  - **Ossingen** (540/day): two low side platforms (`ways 237716062` and `237716063`, `wheelchair=no`, 427.4–427.7 m)
    directly at street level beside `Zur Station` and bus stop `8573199`, with no underpass, footbridge or lift (all
    transfers run flat at level 0 across two unbarriered pedestrian level crossings `ways 1433078543` and `1433078545`).
  Worth checking on a phone:
  - **Räterschen**: steep open east ramp (`way 706624500`, 14.5 % real over its 20 m open trough vs 10.4 % drawn over
    29.9 m), underpass depth (−3.1 m = 472.9 m, sitting 2.65 m below track level 475.55 m; check whether the floor dips
    slightly beneath the tracks), walkable cycleway Im Heidenloch (`way 25487876`) and station forecourt road (`way
    37960661`), cleared `incline=down` on flat north landing ways `685288589`/`1478747741`, and four platform 1 kerb
    steps pinned to level 0 (`step_count=2`).
  - **Rämismühle-Zell**: open 42.7 m SW switchback cutting ramp (`way 34964324`, 8.9 % overall / 11.7 % lower leg around
    the hairpin), open 28.8 m NE ramp (`way 197046000`, 6.9 %) and Tösstalstrasse north sidewalk (3.0 %, −0.47 to −0.16).
  - **Stammheim**: continuous 5.5 % eastwards slope through underpass `way 639068568` and 6.1 % east switchback ramp
    `way 639068581` under the canopy, and platform 1 forecourt approaches (`ways 639068576` at 4.5 % and `709818618` at
    3.2 %) rising 0.6 m from the bus forecourt (−0.15) to level 0.
- Claude's review of the third audit's fixes, fixed (d8a86db4): a stop's board opened beside a journey's panel (wide
  screen) went 222 px too far right (the padding the journey's fit left, counted again: dropped, as follow-cam.ts
  does); ↖'s town is used by the engine asked while typing and by the kept-answers check too (`remoteFor()`), and let go
  on a pick, Clear, a short text or leaving the box; the 3D view's "whole station" choice comes from the board itself
  (`whole` in `platform.views`), not from a platform without a name; the toast while searching sits above a browser's
  keyboard (`--vvh`); the action bar wraps its fare onto a line of its own when Stop, AR, the ticket and Share fill a
  360 px phone; a redrawn bar keeps the focus; Share tapped again while its sheet is open says nothing. Checked
  headless: the board centred at 862 px of 1280 beside the panel, ↖ from Bern, the toast, the bar with AR at 360 px,
  Stadelhofen's chooser.
- A fourth visual UX audit (Gemini: Find your way, Settings, Events and Fares, the time picker), 12 findings, all
  fixed (8212eb79):
  - 3D view: its bar wraps instead of crushing "Start ›" to "Star" (360 px, first person on); "Other way" goes on a
    line of its own on a phone. Half is never lower than peek sideways. The floors' rail hides only when a raised
    sheet would leave it a sliver, and keeps your floor's ring after Back.
  - Settings: the sticky header covers the top 10 px it left open, and a section opened by name lands below it. Its
    choices are whole at 360 px ("Fewer stairs, no escalators") and 44 px tall.
  - Back stays in reach on the Language, Add-ons and event pages. A switch on Add-ons keeps the page where it was
    and an opened "About" open.
  - Event cards show only whole and below the search bar. The fares form sideways stops short of the journey's head.
  - Sideways, the raised journey list has its own time button, since the card with the time chip steps aside.
  - Dark mode: secondary text #aeaeb2 (5:1 on rows), the locate button and the 3D "me" button in the accent ink,
    the time picker's chosen segment lighter than its track. In 3D: the sheet's grip and the floors while stepping.
  - 44 px: the fares form's and dialog's buttons, the toast's action, the map credits, the walking-map credits, rename.
  Checked headless at 360×740, 411×860 and 860×411.
- Merged batch 20 (`zurich-stations-3d-20`). **Three more canton Zürich stations in 3D**: Schottikon, Tann-Dürnten,
  Reutlingen; 112 detailed models now (counted from `stations3d/*.solid.js`). None of the three has a swissBUILDINGS3D exterior (no
  qualifying structure overlaps their platforms). Three left out (`docs/station3d-solid.md`):
  - **Gibswil** (450/day): single side platform 1 (`way 236127250`, 756.6–757.4 m, `wheelchair=yes`) on a single track
    directly at street level beside station building `way 236127248`, Tösstalstrasse and bus stop `8587936` (`Gibswil,
    Bahnhof`, 757.1–757.3 m, 54 m away via flat footpath `way 1148460565`), with no underpass, footbridge or tracks to
    cross (confirmed by AV Kanton Zürich).
  - **Feuerthalen** (340/day): two side platforms 1 and 2 (`ways 239725626` and `239725624`, dead-flat 408.5–409.0 m)
    directly at street level beside station building `way 151294214`, Diessenhoferstrasse (`408.6 m`) and bus stops
    `8510035` (`Feuerthalen, Bahnhofplatz`, 408.4–408.7 m) and `8580596` (`Feuerthalen, Bahnhof`, 408.4–408.5 m), linked
    solely by two flat unbarriered pedestrian level crossings (`ways 1480668430` and `1480668431`), with no underpass,
    footbridge or lift (confirmed by AV Kanton Zürich; same as Ossingen).
  - **Steg** (300/day): single side platform 1 (`way 236019421`, 694.7–695.4 m) on a single track directly at street
    level beside station building `way 236019303`, Bahnhofstrasse (`694.7–695.1 m`) and bus stop `8587950` (`Steg im
    Tösstal, Bahnhof`, 694.7 m, 20 m away), with only a 4-step kerb stair (`way 765839167`, 0.6 m) and flat footpaths,
    and no underpass or footbridge (confirmed by AV Kanton Zürich).
  Worth checking on a phone:
  - **Schottikon**: underpass depth (−3.5 m = 482.5 m from open lower landings `482.95–483.05 m` minus 3 covered portal
    steps vs `481.9 m` from 24 north / 22 south OSM steps at 17 cm/step, **0.52–0.63 m disagreement**; open terrain floor
    taken), cleared `oneway=yes` on St. Gallerstrasse north path (`ways 1011489476` and `1011489468`) and added 8.8 m
    south bus-bay sidewalk stub east from marked refuge-island zebra crossing `node 2089430350` along AV `Mauer` to
    eastbound bus stop `8595914`, cleared `layer=1` on flat Stegackerstrasse stream bridge (`way 37386288`), and ~1.5 m
    westwards platform slope drawn flat.
  - **Tann-Dürnten**: added AV-confirmed 2.4 m east and west Hauptstrasse sidewalk tunnels beneath the railway bridges
    connecting platform 2 stairs and Abernstrasse to the north sidewalks and zebra crossing, ~3.5–4.0 m W → E platform
    slope drawn flat at `516.7 m` (making platform 2 west approach `way 603756875` 12.4 % drawn vs 4.3 % real, and
    platform 1 west kerb steps `way 1020318779` 1.5 m drawn vs ~0.2 m real), walkable paved service lanes (`ways
    34430859` and `31367779`) giving step-free platform 1 access from the west underpass ramp branch (`ways 1020318781`
    and `1020318780`), and Eichholzstrasse stairs `way 1020597479` (4.80 m terrain rise vs 15 steps = 2.55 m, **2.25 m
    difference** because AV maps two short flights separated by a sloping path).
  - **Reutlingen**: Randbühlstrasse road-and-sidewalk underpass (`way 37135030`, `sidewalk=left`, marked walkable) and
    dead-linear 58.5 m NE ramp (`way 96321318`, 10.2 %), step-free village route from SW Randbühlstrasse via the
    underpass and NE ramp (182 m) vs stairs-only west Reutlingerstrasse entrance, and ~1.1 m NW → SE platform slope
    drawn flat.
- Merged batch 21 (`zurich-stations-3d-21`). **Three more canton Zürich stations in 3D**: Langwiesen, Saland,
  Grüenfeld; 115 detailed models now with batch 20 (counted from `stations3d/*.solid.js`). None of the three has a
  swissBUILDINGS3D exterior (no qualifying structure overlaps their platforms). The branch also renamed Otelfingen
  Golfpark's level 0 to "Street level" in the builder by mistake (an edit meant for Grüenfeld, without rebuilding
  Otelfingen): left out of the merge. Four left out (`docs/station3d-solid.md`):
  - **Dinhard** (240/day): single side platform (`way 131591910`, untagged `ref`, BehiG P 55, 462.8–463.3 m) on single
    track 821 directly at street level beside `Sagiweg` (only flat footpaths plus two 4-step kerb stairs), with no
    underpass, footbridge or lift (nothing to cross; `Sagiweg` crosses track 821 at grade via barriered level crossing
    `node 431292787` to bus stop `8576298` 116–132 m north).
  - **Fischenthal** (230/day): two side platforms 1 and 2 (`ways 236298358` and `236298357`, BehiG P 55, 734.6–735.6 m)
    at street level with no underpass, cross-track footbridge or lift — all transfers between platforms run flat at
    level 0 across the south barrier-controlled level crossing on `Schönaustrasse`/`Grundbach` (`nodes 1274390061` and
    `6208670241`), with only short kerb/door steps and `Stationsstrasse` sloping 2.2 m down to `Tösstalstrasse` and bus
    stop `8587933`.
  - **Thalheim-Altikon** (210/day): two low side platforms 2 and 3 (`ways 237408892` and `237408894`, BehiG P 25,
    445.7–446.4 m) directly at street level beside station building `way 237408887`, `Stationsstrasse` and bus stop
    `8576301`, with no underpass, footbridge, steps or lift (all transfers run flat at level 0 across two unbarriered
    pedestrian level crossings `ways 1487221175` and `1487221290`; `Im Obmann` `way 40012092` 46 m north carries a stray
    `layer=-1` in OSM but reads dead-flat 445.7–445.9 m in terrain and crosses at grade).
  - **Zweidlen** (120/day): two low side platforms 2 and 3 (`ways 234333359` and `234333360`, BehiG ≤P 20 / P 20,
    367.9–368.2 m) directly at street level beside `Bahnhofstrasse` and bus stop `8575950`, with no underpass,
    footbridge, steps or lift (all transfers run flat at level 0 across two unbarriered pedestrian level crossings `ways
    1484953124` and `1484953125`).
  Worth checking on a phone:
  - **Langwiesen**: 30.8 m open embankment ramp (first leg of `way 79388175`, 11.4 % real / 12.0 % drawn), 7.1 m direct
    south underpass approach from `Bahnstrasse` (12.7 % real / 8.9 % drawn, omitting intermediate `node 276062987`), and
    unnumbered east bus edge of `8510037` at `(106.4, 40.9)` (5 m off south sidewalk; OSM maps no `bus_stop` nodes here).
  - **Saland**: added 13.4 m east Tösstalstrasse sidewalk link from `way 1408243699` to northbound bus stop `8583693`
    `(56.9, -73.0)`, west sidewalk extension across the full-barrier south level crossing (`nodes 305987181`/`2909983040`)
    to platform 2 paved access road `way 659910570` (confirming the ~157 m step-free transfer between platforms 1 and 2,
    matching OSM `wheelchair=limited`), and walkable station forecourt driveways.
  - **Grüenfeld**: 18.1 m L-shaped SE staircase (`way 25767962`) and 13.4 m NW staircase (`way 816252287`), where OSM
    omits step counts and `level`/`incline` tags (both open mouths measured directly in swisstopo DTM at 587.6–587.8 m =
    −4.3 m), step-free platform 1 access from `Frohbergstrasse` (`way 816252288`, 5.7 m, 8.8 % real), and omitted bus
    stop `8576118` (`Samstagern, Frohberg`, 113–123 m north across a residential quarter).
- **Review of audit-4 and review fixes, all 10 findings fixed**:
  - **3D view bar:** "Other way" sits in its own row below the bar (DOM and visual order match; never jumps to the
    right when Play/POV are hidden or a floor is picked); "where you are" and "All steps" are grouped in `.stv-end` so
    they stay together on the right even at 30 px font; `full` is at least 260 px on short screens (`<= half`); a
    focused floor adds a "Whole way" button beside Start and stops pointing to a hidden rail button; focus on a floor
    moves to the grip if the rail hides.
  - **Stop board beside wide place panel:** `openStopBoard()` offsets 222 px for `placeView.side` as well as
    `journey-mode`.
  - **Layout-only 3D stations:** whole-station boards pass no middle coordinate (`whole ? undefined : edge.ll`), matching
    modelled stations.
  - **Settings, Language & Add-ons:** `.set-choice` drops its `<select>` to line 2 whenever it would clip (fixes 411 px
    too); Language (`118 px`) and Add-ons (`58 px`) add `scroll-padding-top`; Settings scales `scroll-padding-top` with
    `--tz` and measures `.set-top` on `reveal()` (cleared on `hide()`).
  - **Clock chip:** sits above `.map-attrib a::after` (`z-index: 1`) so tapping its bottom edge doesn't open swisstopo.
  Checked headless at 360×740, 411×860, 860×290, 30 px font and 200 % text.
- **Neon review of `03ad9a1c` fixes** (4 findings fixed in `261df26a`): `"Whole way"` and `"Start"` on a picked floor keep focus (`dataset.k` + `focusNext = 'start'`); Settings' `scroll-padding-top` now updates live via `ResizeObserver` on `.set-top` while open; the 3D sheet caps `max-height` and drag `max` below `.stv-close` on very short screens (`<= 314 px`); `insets()` reads `activeElement` before hiding `.stv-floors` and clears `stv-floors-tight` on open/close.
- **Fifth visual UX audit (Neon; journey details, map long press & pins, Arabic RTL, departure boards in depth)** — all 11 findings addressed (respecting prior decisions to keep operator badge colours at >=3:1 and full-width board rows / walking steps compact):
  - **Map controls vs sheets & pin hint:** `#northBtn` and `#locateBtn` now hide (with `pointer-events: none`) when `#journey` is at `full`, `#areaChip` hides when `#placeSheet` is at `full`, and a `sheet-high` class hides them (plus `.map-foot`) during drags over the top controls. On phones (`< 700 px`), `.float-chip` (`#pinHint`, `#areaChip`) reserves the 56 px right FAB column so `#locateBtn` never covers `#pinHint`'s `Cancel` button at 360 px.
  - **Arabic (RTL) translation & layout:** coach-plan platform sectors (`B·C`) and numeric coach classes stay untranslated (`translate="no"`, no longer "Before Christ"); stand-card sectors, `"Then stops at"` stop names, ride-card headsigns, and follow-card destinations keep sign names untranslated while search subtitles now translate generic transport modes, categories, and distances without translating proper-noun addresses/towns. `.tr-rtl` anchors text left inside the LTR layout (without isolating inline `<span>`s), widens the timeline time column with right padding (`21 px` gap to the walking icon instead of `-3 px` collision), eliminates the 86 px step icon gap and Settings/Saved places alignment split, and lets Arabic journey-list rows wrap cleanly without fading out the final badge.
  - **Journey sheet walking steps, landscape & handle:** stepping through walking directions scrolls `.steps .step.active` into the visible slice of `jBody` above `#jFoot` (even at `mid`, using temporary bottom padding cleared at `full`/overview); landscape snaps `mid` to `low` when `low - mid < 60 px` (eliminating the 24 px sliced sliver at 860×411); tapping `#jHandle` now cycles `low → mid → full → low` (or `low ↔ full` sideways), and `#placeSheet`'s handle cycles `mid → full → peek`.
  - **Scrollbars, focus & contrast:** hid scrollbars on `.pf-list` and `.kj .coach-order`; `followTrip()` / `showLine()` focus `.follow-card .fc-text b`, `showQuay()` / `goToStep()` focus `.overview-btn`, and `overview()` restores focus to the triggering step (`.walk-sum` / `.stand`); darkened `--handle` (`#8b919c` / `#666d78`, >3:1) and light-mode 1st-class coach bar (`#9e7b00`, 3.6:1); added `data-map-view="satellite"` so `.place-pin` labels switch to white with a dark halo over aerial tiles in light theme too.
  - **44 px targets & board/follow polish:** `#areaChip`, `#jHandle` (26 px grip), `.walk-sum`, `.ride-line.follow`, `.view3d` (6 px margin above `.expander`), `.pin-tok`, `.trip-pin`, `.place-pin` (`min-width: 44px`), and upward `.map-attrib a::after` (`inset: -26px -2px -6px`, clock chip still on top); changed-platform chips on departure boards gain an alert-triangle icon + `title`; `.follow-card` sits at `left: 12px` in landscape when no journey/place panel or line picker is open.
  Checked headless at 360×740, 860×411, light/dark, satellite, and Arabic (`ar`).
- Merged batch 22 (`zurich-stations-3d-22`). **Five SZU Sihltal stations in 3D**: Adliswil, Langnau-Gattikon,
  Sood-Oberleimbach, Wildpark-Höfli, Sihlau; 120 detailed models now (counted from `stations3d/*.solid.js`; SZU
  stations are outside SBB's passenger counts and SBB's open-data layers). Adliswil and Langnau-Gattikon have
  swissBUILDINGS3D exteriors; Sood-Oberleimbach, Wildpark-Höfli and Sihlau have no exterior file (no qualifying
  swissBUILDINGS3D structure overlaps their platforms). Four flat at-grade SZU stations left out
  (`docs/station3d-solid.md`):
  - **Sihlwald** (`8503098`): two side platforms (ways 33926821 and 110980709) dead flat at street level (484.3–484.6 m)
    beside Alte Sihltalstrasse and bus stop `8590807`, with no underpass, footbridge, stairs or lift (transfers cross
    flat via unbarriered level crossings ways 110980712 and 110980713, as at Ossingen).
  - **Uitikon Waldegg** (`8503055`): single side platform 1 (way 80572599, 620.5–621.1 m) directly beside Neuhausstrasse
    and bus stop `8575014`, with no underpass, footbridge or lift (nothing to cross).
  - **Uetliberg** (`8503057`): two-track terminal wrapped at grade by one continuous U-shaped paved platform polygon
    (way 694650959, 810.8–813.3 m) beside Gratstrasse and rail-replacement stop `8511418`, with no underpass,
    cross-track footbridge or lift (as at Bauma).
  - **Ringlikon** (`8503056`): two side platforms (ways 54374708 and 54374707, 683.2–684.9 m) on a passing loop linked
    only at grade by an unbarriered level crossing at Schwendenholzweg (nodes 81971638 and 685205897), with no stairs,
    underpass, footbridge or lift (as at Ossingen).
  Worth checking on a phone:
  - **Adliswil**: where the 1.7 m east rise from the underpass (447.7 m, from three step counts agreeing within 0.26 m)
    up to the open east courtyard (449.4 m) starts (modelled uniformly at 7.4–7.5 % east of island lift `node
    1265111143`) and the current Bahnhof Adliswil construction detour (`landuse=construction` way 1499016823; east lift
    `node 7935501084` closed in OSM); Sonnenbergfussweg west cutting ramp (`way 104129127`, 13.6 % over 41 m, near the
    14 % step-free threshold); and two skipped distant unlettered ATLAS edges of `8590464` (266–290 m SE).
  - **Langnau-Gattikon**: AV-repaired 26.2 m north island ramp extending OSM's truncated 14.5 m `way 110980719` along
    AV `Mauer` walls to `(+0.65, +39.20)` (13.2 %, step-free) and AV-notched `Bahnsteig` U-outline of island 2/3;
    uncounted south island stairs (`way 111425529`) under the canopy and gently sloping north/Sihltalstrasse underpasses.
  - **Sood-Oberleimbach**: **2.0 m disagreement** between the 40-step east spiral footbridge deck (`+6.7 m = 450.4 m`,
    ways 1159705254 + 1159705250) and open swisstopo terrain at the west Bürgliweg abutment (`+4.7 m = 448.4 m`, node
    10785165259) — verify whether west span `way 1217525665` (46.4 m over Sihltalstrasse) slopes ~4.3 % westwards or
    whether the east spiral risers are shallower than 17 cm; east spiral ramp/stairs (`highway=steps` +
    `ramp:wheelchair=yes`, kept as stairs with east lift `node 7904829542` as the step-free way); and walkable west
    forecourt lane (`way 1064288720`) linking the west tower to `8511412`.
  - **Wildpark-Höfli**: open east platform ramp (44.2 m at 8.6–9.3 %) and west Zelgweg ramp (27.9 m at 11.1 %) through
    underpass `way 35781842` (converted from `highway=service, motorcar=no`, both open mouths 457.10 m), merged west
    stairs (`ways 1218243854` + `1218243857`) to Sihltalstrasse, and omitted rail-replacement stop `8511414` (135 m SW).
  - **Sihlau**: stairs-only SW exit of the underpass (three open flights with stroller runnels only,
    `ramp:stroller=yes`), so crossing between platform 1 and bus stop `8511413` is stairs-only while platform 1 is
    step-free from Sihlaustrasse and `8511413` is step-free from the NE underpass ramp (8.0 % real / 10.4 % drawn); and
    Sihlstrasse sidewalk snapped 0.5–0.7 m to level 0 with added node `(18.1, 5.0)` beside `8511413`.
- Merged batch 24 (`zurich-stations-3d-24`). **Three major Swiss stations outside canton Zürich in 3D**: Biel/Bienne
  (`8504300`, 53,200/weekday), Renens VD (`8501118`, 51,800/weekday) and St. Gallen (`8506302`, 51,300/weekday); 123
  detailed models now (counted from `stations3d/*.solid.js`). All three have swissBUILDINGS3D exteriors (19.5, 2.7 and
  51.8 kB; 326 kB added, 1,317 stations in 5.52 MB). Biel/Bienne uses Amtliche Vermessung Kanton Bern (7 canopies;
  underpasses sit at street level 0); Renens VD and St. Gallen are built without AV (Canton Vaud WFS requires cantonal
  release; Canton St. Gallen lists no open-data licence and AGB §18 forbids redistribution). None skipped. Worth checking
  on a phone:
  - **Biel/Bienne**: elevated SBB platforms (+4.4 m from median 26 OSM steps and terrain) above street-level
    underpasses, Bahnhofplatz and ASm track 11 (Bahnhofplatz rises 0.4–1.0 m above the 433.0 m underpass portals, drawn
    flat), repaired OSM levels/directions on the west underpass (`Bahnhof-Passage`) stairs and escalators, platform
    ramps (11.2–11.8 %), Carterminal (`8510672`) and bus bays `A–O`/`S` (`8576391`), and 2 short (3 m) edges left by
    `station3d_clear.py` beside platform 1's ramp well.
  - **Renens VD**: underpass depth (−5.9 m from 34–35 steps on Place de la Gare, 2/3 and 4/5 vs `step_count=30` = 5.1 m
    on platform 7 stairs `way 1267795997`, **0.8 m disagreement**; −5.9 m matches all three ramps at 11.6–12.8 %),
    south *Rayon Vert* upper flight `way 913886515` (`step_count=39` above 13-step lower flight `1016197307`, vs 40
    steps on all four platform flights; mid-landing placed at +2.2 m and bridge at +6.8 m), platform 7 *Rayon Vert*
    stairs/escalator (`1267796000`/`6001`) flipped from `incline=up` to `down` (verify escalator direction on site),
    cleared `access=customers` on the four public SBB *Rayon Vert* lifts, skipped two duplicate ATLAS `8530749` edges
    `A` north of track 7, ATLAS `8511875` bay `C` lying 67 m south of OSM platform `C`, added `local_ref=K` on bus node
    `6799506425`, omitted hillside Migros mall and municipal east tunnel / *Passerelle du 1er Août*, and 8 short (3–5 m)
    edges left by `station3d_clear.py` at tight platform wells.
  - **St. Gallen**: West underpass open SW cutting ramp (`ways 25749580`/`1122127557`) reads 666.6 m (−3.1 m) at its
    portal, **0.5 m shallower** than Rathausunterführung's 666.1 m (−3.6 m from 30 north steps and platform 6/7's open
    11.3 % ramp cut; check whether the West ramp dips 0.5 m under the OST roof or the historic West underpass is ~0.5 m
    shallower), West NW stairs to OST Campusplatz (`way 350826602`, `step_count=18` = 3.06 m below the 671.5 m deck →
    668.4 m, **>2 m disagreement** and impossible under tracks at 669.7 m; likely one flight only or miscounted),
    repaired dead-end top of Rathaus SE stairs `1225613051` onto platform 1, fixed ground-floor station hall corridors
    mistagged `layer=-1` and plaza `1123077421` sharing the West ramp bottom node, bus islands `B/C` and `E/F` linked
    across 7 m (no OSM footways onto them), omitted OST tower / Hauptpost–Neumarkt mall (`fixme=imprecise`) / Rosenberg
    hillside stairs, and 2 edges left by `station3d_clear.py` beside the Kornhausstrasse U-turn stair well.
- Merged batch 27 (`zurich-stations-3d-27`). **Three major Swiss stations outside canton Zürich in 3D**: Schaffhausen (`8503424`,
  27,600/weekday), Brugg AG (`8500309`, 26,400/weekday) and Visp (`8501605`, 26,400/weekday); 135 detailed models now
  (counted from `stations3d/*.solid.js`). All three have swissBUILDINGS3D exteriors (25.5, 15.4
  and 2.2 kB; 471 kB added across 100 added detailed models, 1,329 stations in 5.67 MB). Built without AV (SH, AG and VS all publish open AV on `geodienste.ch` and can be layered in a follow-up). None skipped. Worth checking on a phone:
  - **Schaffhausen**: south underpass west branch (`way 379325598`, 22.2 m) rises gently westward toward Spitalstrasse
    (20-step west stairs `377610936`/`937` imply 400.3–400.6 m, **0.6–0.7 m higher** than under tracks 2–6; kept on −1
    so west lift `3809916599` stays on whole levels `−1;0`), south underpass east landing `377611695` placed at −0.86
    (−3.7 m) instead of OSM's `−0.5` (which made 5.4 m ramp `1222517724` 41 %; now 11.1 %), north Bahnhofstrasse falls
    **1.3–2.6 m** below platform level toward Durach (Löwengässchen east ramp top at −0.30 = 402.9 m giving 11.2 %
    drawn vs 10.4 % real; north bus bays `G`/`E` at 401.6–401.7 m drawn on level 0), OSM ramp `incline` tags
    (6.1–7.6 %) appear to be clinometer degrees tagged as percent (`tan 7.2° = 12.6 %` vs terrain 10.4–12.1 %), south
    island ramps `207087839` / `172527019` and north ramp `291491757` grade 14.7–15.1 % as traced, added Spitalstrasse
    east sidewalk linking `8510623` to west lift `3809916599`, ATLAS merges north/south duplicate `E` and `H` bays into
    one stop each, and 0 edges left by `station3d_clear.py`.
  - **Brugg AG**: stairs-only south underpass (`348.1 m` = −4.6 m in terrain and 19 steps on `way 317693640`, agreeing
    to 0.03 m) sits **~0.6 m deeper** than the north underpass (`348.7 m` = −4.0 m from 20 steps on `386161464`; both
    kept on −1 = −4.1 m so both get derived floor slabs and all 4 lifts stay on `−1;0`), Campus SE ramp (`386161478` +
    `386161467`) combined along collinear 9.1 + 10.3 m legs = 19.4 m (21.1 %, `wheelchair=false`; avoids 39.6 % cliff
    on `386161467` alone — check real Campus SE ramp length/grade on site, as wheelchair routes use adjacent Campus
    lift `386161491` while non-wheelchair `stepFree` still prefers the ramp over the 36 s lift), Platform 1 lift
    `386161486` linked explicitly onto both Platform 1 and Bus D, added Bahnhof/Zentrum bus island walkway through bays
    `B`/`C`, subdivided Campus footway `1135378111` opposite bays `I`, `K–O`, and 0 edges left by `station3d_clear.py`.
  - **Visp**: MGB side platform 1 (`way 281369783`) tags `wheelchair=yes` in OSM but maps **no lift or ramp** (only
    east stairs `530832333` and west 24-step stairs `530832339`), so Platform 1 is stairs-only in the model (check real
    step-free access through station building `175565546` on site; platforms 2–7 and all bus bays are step-free via the
    three 10.2–10.4 % island ramps), east pedestrian underpass (`way 175567001`, street-to-street only) open south mouth
    dips **~1.3 m** below main underpass (`645.8–645.9 m` vs `647.1 m`; kept on level 0), added south Terbinerstrasse /
    Brückenweg sidewalk linking Bahnhofplatz to bus bay `O` and east underpass, and 13 short (4–10 m) level-1
    cross-platform edges left by `station3d_clear.py` on islands 2/3, 4/5 and 6/7 at `x = −31..−14` where
    `station3d_solid.py`'s full-length ramp well overlaps the 16 m solid platform deck between each island's stair and
    ramp holes.
- **Neon review of `261df26a` and `017fcc7a` (all 10 findings fixed) + Android wrapper polish**:
  - **Sheet drag & padding cleanup:** added `cancelSheetDrag()` in `sheet.ts` (called on `endJourney()`, `openSheet()`, and wide-screen resize) plus `pointercancel` cleanup on mouse drags, and reset `place-sheet.ts` `dragging` on `hidePanel()` / `wide()` resize so `body.sheet-high` and `dragging` never get stuck mid-drag. Cleared `jBody.style.paddingBottom` whenever `!sheet.focus` in `renderBody()` and unconditionally in `endJourney()`.
  - **Arabic (RTL) bidi, ladders & search subtitles:** restored `unicode-bidi: plaintext` on flex-item `<span>`s and `<summary>` (`.jhead-times > span`, `.stand-dir > span`, `.ps-open`, `.float-chip.hint > span`, etc.); widened `.tr-rtl .kj .lad-row` / `.lad-jog` to `62px` and kept `6px` right padding on `.lad-row > .tl-time`; exported `fillSubtitle()` (gating `station` on `origin !== 'gazetteer'`) so history/starred station subtitles and `categoryRow` labels translate cleanly while place names stay untranslated.
  - **Focus & 44 px targets:** landscape `goToStep()` / `showQuay()` at `low` focus visible `#jHead` heading / `#jHandle` instead of occluded `.overview-btn`; `stopFollowing()` restores focus to `.fc-text b` (when a line picker stays open) or the matching `[data-follow-step]` / `#jHead` / `#jHandle` (including post-`queueSheet` rAF); `.float-chip.hint button` uses `min-height: 26px` (no vertical clip at 200 % text); `.kj .step-views > button { margin: 0 }` moved after `.view3d`; `setDetent` compares post-normalization detent; standalone place-card handle says `"Show more of the place"`; `.place-pin` gets `min-height: 44px` and `.pf-widget` grows to `44 × 44 px`.
  - **Android wrapper (`Santiago-de-Claude-apk` `708abf5`):** null-activity guards in `AppBridgePlugin`, 4 Hz direct sensor-hub sampling + `active` guard in `BarometerPlugin`, hash-preserving `onNewIntent()` in `MainActivity`, and departures widget polish (48 dp refresh button, symmetric 14 dp right row padding, and alert-triangle icon beside changed platforms). Fresh APK (`0.2.494787-9d266f19`, 80.1 MB, 123 3D stations) verified on `Pixel_Android16` (St. Gallen 3D view + Back stack).
- Merged batch 23 (`zurich-stations-3d-23`). **Three busy stations near Zürich outside canton Zürich in 3D**: Zug (ZG,
  47,200/day), Baden (AG, 38,500/day), Rapperswil SG (SG, 27,000/day); 126 detailed models now (counted from
  `stations3d/*.solid.js`), none left out. All three have swissBUILDINGS3D exteriors (370 kB across the 91 added
  detailed models; 1,320 stations in 5.57 MB). Cadastral survey (`tools/station3d_av.py`, `geodienste.ch` WFS): Cantons
  Zug (ZG) and Aargau (AG) now publish it under opendata.swiss free terms with attribution and are used for Zug and
  Baden; Canton St. Gallen (SG) links its own AGB (clause 18b forbids redistribution without express permission), so
  Rapperswil SG is built without it. Worth checking on a phone:
  - **Zug**: three step-vs-terrain differences above 0.5 m (North Underpass platform 7 switchback stairs 17+17 steps =
    5.78 m vs 6.30 m open terrain, 0.52 m; Grafenaustrasse SW underpass `way 379751874` 36 steps = 6.12 m vs 6.70 m
    terrain, 0.58 m; Landis & Gyr south stairs `way 1311739996` 21 steps = 3.57 m vs 3.00 m terrain, 0.57 m — open
    terrain taken for all three, with backwards `incline` flipped on `way 31818627` and `way 1311739996`), extended
    36-step North Underpass staircases (`ways 379747835/838/818`, drawn 6.6–7.4 m in OSM outside AV tunnel cover,
    extended 3.1–3.9 m along their covered stubs to 10.5 m), repaired level-1 lift path `way 379720071` (shared level-0
    node `3830421891`), removed unlinked Velostation lift node `12157691824`, split Bahnhofplatz loop `way 700158649` for
    step-free south ramps onto platform 3/4 (11.7 % and 8.3 %), walkable 34 m Metalli Passage west ramp (`way 379747825`,
    10.0 % drawn / 11.4 % real) with unmapped Metalli mall basement `way 29898669` left out, 1.6–3.1 m sidewalk links for
    Metalli/Bahnhof bays A–D, and two unbendable edges left by `station3d_clear` (`way 379720066` 2 m lift approach on
    level 0 and level-1 indoor bridge corridor `way 379736076`).
  - **Baden**: three Main Underpass ramps (`way 386361961` on platform 2/3 — also mis-tagged `highway=steps, conveying=yes`
    beside `surface=asphalt` — `way 386361954` on platform 4/5, and `way 386361940` at Bahnhof West) drawn only
    19.8–19.9 m long in OSM (22.7 %) but measured by Canton Aargau AV `Mauer` ramp troughs at 42.2–45.0 m (9.9–10.8 %,
    step-free; extended to their surveyed ends), *Unterführung Sterk* west 30-step stairs `way 386370070` (5.10 m at
    17 cm/step vs 4.20 m open terrain, **0.90 m disagreement**; open terrain taken) and east ramp `way 386370064`
    (12.6 % drawn / 10.9 % real), Metro Shop north exits (`ways 386203483` and `386361994`) opening flat at level −1 into
    Postautostation bays A–H (380.8–381.4 m) and Bahnhofplatz (381.0–381.2 m), clamped north Parkhaus lift `3896806037`
    from `1;0;-1;-2` to `-1;0`, added bus links for Bahnhof Ost K–N (4.3–4.4 m) and Bahnhof West Q–W (1.2–3.1 m) plus
    7.4 m gap repair on `way 24491534` connecting bus Y's sidewalk to Langhaus, and 7 unbendable edges left by
    `station3d_clear` (north lift door approach on level 0 and 6 short platform spanner edges grazing OSM's shortened ramp
    inner wells).
  - **Rapperswil SG**: continuous 39 m north underpass ramp (covered bend on `way 443444985` rising 10.9 % to open portal
    `471611598` at 406.1 m + open `way 241613347` at 10.4 % real / 12.1 % drawn), 6.9 m crossing across 30 km/h
    `lane_markings=no` Oberseestrasse to Bahnhof Süd westbound platform `way 762680431` and eastbound stop kerb marked
    beside `node 3152077097`, separated ground sidewalk `way 39363187` from underground main underpass node `8479031935`,
    omitted 318 m east ATLAS edge of `8576090` (outside the station extent) and OST Campus rooms south of `y = -66.5`,
    and built without cadastral survey walls (SG AGB restriction).
- **UX Audit 6 (all 21 findings fixed: H1–H8, M1–M8, L1–L5)**:
  - **Android 135–200 % large text & landscape:** switched `.kj` to unitless `16px/1.25` line-height; scaled `.tl-row`/`.lad-row`/`.lad-jog` time columns and `.tl-row.alight` offsets with `--tz`; added `.sheet-scroll-all` in `sheet.ts` + `journey-actions.ts` (sticky handle, whole sheet scrolls when header+footer exceed 55 % of raised sheet height, `--foot-h` on `.sheet-end`) so `#jBody` is never crushed to `0 px` in landscape at 200 %; wrapped `.pf-row` under `.big-text` (`.pf-to` never `0 px`), wrapped `.pf-box` with viewport-clamped `max-height` and lower `platforms.ts` floor (`64 px` in big-text/short screens) so `Directions` never clips off the bottom; wrapped `#tSheet` `.t-field` inputs and stacked `.t-actions` under `[data-big-text]` with scrollable `#tSheet` and `min-height: 50px` `.t-btn`; widened `.jrow-l3` wrapping to `.big-text` and freed `.kj .badge`/`.chain-walk`/`.tag` heights; embedded `text-zoom.ts` in `station3d-solid.html` with `--tz`-scaled `#top` right margin and scrollable `#step`/`#floors`; wrapped Settings `.set-nav` and stacked `.dev-clock` under `[data-big-text]`; widened `.stv-floor` + `.stv-top` margin, nudged `.used::after` dot, darkened `.sx-start`/`.sx-entr` to `#197a41` (> 5.3:1), matched `.ar-trip` to `44 px` height, and freed `.chip`/`.pf-go`/`.pf-3d`/`.ps-action` heights.
  - **Onboarding, AR/Scan & Dev a11y:** made `.ob-plan` scrollable with `overflow-wrap: anywhere` headings, compact `<520 px` spacing, flexible `.ob-fast`, and `#obSkip` focus on demo `error`; added opener/focus/`inert` management to `openScan()`/`closeScan()`, raised `.sv-top` (`z-index: 4`), stacked `.ar-dbg` and `.ar-info` inside `.ar-dock` (capped `35vh` scrollable `.ar-dbg`, `44 px` Save button, `Close AR camera` label), scaled `.sv-deps time` with `--tz`, wrapped `.sv-debug`; hid `body.sim-mode > .map-foot`, added `#simClose` focus (surviving async `SETTINGS.close()`), `Escape` close, and padded `.sim-actions button`.
  - **Offline, time picker, 44 px targets & reduced motion:** raised the sheet to `mid`/`full` when rendering cached `.jcopy` offline; appended the year in `swissDayLabel()` when crossing years (tested in `tools/test_clock.mts`), checked `meta.validFrom`/`validTo` on `!opts` with `low`-detent collapse and a `"Leave now"` button when a custom date/time returns no routes; moved partial-offline search notice to top of `#results` and showed an offline toast for empty offline categories; brought `#clear`, `.row-board`, `#paceNoteGo`, `.clock-chip`, `#simSpeed`, `#devSpeed`, `.saved-rename`, `.dev-clock input`, `.coach-retry`, and `.sv-retry` to `>= 44 px` targets; closed the 6 remaining `prefers-reduced-motion: reduce` gaps. Verified: `npm run check` (6/6), `npm test` (64/64), `build.mts --release`, and headless Chrome `verify_audit6.mjs` (18/18 PASS).
- **Neon Android wrapper, bridge & `c1ece24e` audit (all 12 findings + 3 Android QoL gaps fixed)**:
  - **Web bridge & `c1ece24e` fixes:** added `LAYERS.replaceAddress()` and `window.__openAppLink` so warm Android intents replace layers without zombie Back entries or `pending` drops (with per-hash shortcut dedupe); bypassed `https://localhost` interception in `src/sw/sw.ts` (avoiding the Capacitor cold-start SW race, broken offline fallback, and asset duplication while keeping remote map-tile caching); added `EARLY_GEO.restart()` and `recoverWatch()` on `visibilitychange` + `locate()` so live GPS recovers after granting Location in Android Settings; fixed `cancelSheetDrag()`/`resetDrag()` re-entry on continuing `touchmove` in `sheet.ts` and `place-sheet.ts`; kept recent/starred POI street addresses and towns untranslated in `fillSubtitle()`; added `.sub-text` to `.tr-rtl` bidi list and restored focus on standalone/wide `stopFollowing()`; added one-tap `"Open Settings"` button on Android camera denial (`stopvision.ts`) and native `AppBridge.vibrate` fallback in `alight-buzz.ts`.
  - **Android wrapper (`Santiago-de-Claude-apk` `70489ed`):** unconditionally installed `navigator.wakeLock` → `AppBridge.keepAwake` (`FLAG_KEEP_SCREEN_ON`) in `android-bridge.js`; wired `MainActivity.onNewIntent()` to `window.__openAppLink`, added static non-capturing `ServiceWorkerClient`, overrode `onGeolocationPermissionsShowPrompt` to stop Approximate-location re-prompt loops, resolved shortened Google Maps share links (`maps.app.goo.gl` / `goo.gl/maps`, including EU `consent.google.*` `continue` extraction) off the UI thread, stripped trailing punctuation + capped share lengths in `localLink()`, called `view.destroy()` on `onRenderProcessGone()`, and gated `onConfigurationChanged()` on actual `fontScale`/`uiMode` changes; persisted/cancelled stop alarm IDs natively on `"Stop following"` + persisted `STOPPED` race-safely + posted immediate disruption alerts directly without `AlarmManager` delay (`RemindPlugin`/`RemindReceiver`); synchronized `BarometerPlugin` state with `resumed` tracking and plugin-thread `execute()` dispatch; checked `upcoming(cached)` and collapsed unused platform columns on unsigned stops in `BoardWidget`; added `AppBridgePlugin.vibrate()`. Fresh APK (`0.2.494819-324d2701`, 80.2 MB) verified on `Pixel_Android16`.
- Merged batch 25 (`zurich-stations-3d-25`). **Three major Swiss stations outside canton Zürich in 3D**:
  Lugano (`8505300`, 35,600/weekday; plus Lugano FLP `8505391`, Stazione `8505380` and Stazione Nord `8591805`), Thun
  (`8507100`, 35,500/weekday; plus Thun, Bahnhof `8507180` and Thun (See) `8507150`) and Fribourg/Freiburg (`8504100`,
  34,600/weekday; plus Gare routière `8504881`, Pl. Gare `8592374`, gare/Colisée `8503889`, gare/Tivoli `8588352` and
  Richemond/gare `8511792`); 129 detailed models now (counted from `stations3d/*.solid.js`). All three have
  swissBUILDINGS3D exteriors (1.2, 2.2 and 39.2 kB; 412 kB added across 94 added detailed models, 1,323 stations in 5.61 MB). Thun uses Amtliche
  Vermessung Kanton Bern (13 measured underground walls totalling 221 m, 8 floor fills totalling 151 m², 7 canopies);
  Lugano (TI) and Fribourg/Freiburg (FR) are built without AV. None skipped. Worth checking on a phone:
  - **Lugano**: five hillside levels (0 down to −4 at Via Paolo Regazzoni, −20.0 m = 314.8 m matching swisstopo terrain
    to 0.05 m across 118 steps); north FLP stairs (`way 368924524`, `step_count=15` = 2.55 m vs 3.6 m terrain drop —
    **1.05 m disagreement**, with inverted `incline=down`); Besso east lift `13351510936` omitted until its upper floor
    is mapped in OSM; funicular stop `8530462` left out of `uics` due to its 16.7 m ATLAS offset from the level −1
    boarding platforms (hall and platforms still modelled with entrance `Funicolare Lugano–Città`); omitted `8575273`
    Via Sorengo (active Besso terminal construction) and `8575286` Piazza Besso (uncounted hillside stairs); Provisorium
    north platform 1 stairs `1455792290` drawn flat at level 0; and 2 short (4–6 m) edges left by `station3d_clear.py`
    beside platform 2/3's south ramp well.
  - **Thun**: all five counted main-underpass stairs agree within ±0.4 m on −4.5 m (555.9 m) and the north underpass's
    26 steps match its open NE terrain mouth to 0.02 m (no >0.5 m disagreement), while level 0 drops 1.1–1.3 m from the
    platforms (560.4 m) to Seefeldstrasse / bus `X` (559.1 m) and Thun (See) boat quay (558.2–558.9 m, drawn flat); bus
    bays `D–M` linked across 0.2–2.4 m inferred gaps to Bahnhofplatz, bus `X` ATLAS points 65–92 m SW tied to OSM
    platform `X`, bus `Z` tied 5–22 m off Aarefeldplatz paths, duplicate unnumbered ATLAS `8507180` edge at bay `I`
    skipped, and 9 short (5–9 m) edges left by `station3d_clear.py` beside tight platform ramp wells.
  - **Fribourg/Freiburg**: *Passage inférieur Sud* (opened Dec 2024, post-dating swissALTI3D) north 2/3 branch
    (`ways 1230667683`/`684`) modelled as sloping gently +1.96 m (4.7 %) to mid-landing `0.34` to reconcile the 22-step
    upper stairs and 25.2 m (15.0 %) upper ramp (verify on site whether that corridor slopes up ~2 m); **1.0 m**
    step-count spread across the north underpass stairs (31 steps on 2/3 vs 37 on 4/5; platform 1 stairs `185198653`
    drawn short at 6.7 m = 85 % in OSM); 0.8–2.5 m street slope across level 0 (Place de la Gare 624.3 m down to Gare
    routière 622.9 m and bus `C` 621.8 m) and 3–4 m rise westward on level 1 to Richemond/gare (632.1–633.3 m); 13 m of
    BehiG kerb 1 north of OSM platform 1 (island 2/3 extended +47 m² along kerbs 2 and 3); and 6 short (5–9 m) edges
    left by `station3d_clear.py` beside platform 4/5's south ramp well.
- **Neon reviews of `ca57eddf` (all 14 findings) and `324d2701` / APK `70489ed` (all 13 findings) fixed**:
  - **UX & layout (`ca57eddf` review):** fixed `.sheet-scroll-all` sticky handle via `.sheet-top { display: contents }` + `34 px` scroll inset in `scrollActiveStep()` / `showChosen()`; captured `hooks.opener` before `body.ar-open` hides `#jFoot` and set AR `aria-label`s in `buildUI()` (querying `.sv` in `arLayer()`); moved `.ar-dbg` scroll onto `.ar-dbg > div` so tall debug text scrolls from top; made `.pf-pop .maplibregl-popup-content` a flex column (`overflow: hidden` when `.pf-list` is present) + `.pf-box { flex: 1 1 auto; min-height: 0 }` so `Directions` never clips; added `box-sizing: border-box` and `780px` breakpoint in `station3d-solid.html`; widened `.stv-top` right clearance for half-level buttons; scaled `.kj .tl-cue` (`calc(16px * var(--tz, 1))`) and converted remaining fixed-px `.kj` `line-height`s to unitless; fixed `body.sim-mode .map-foot` cascade at `>=700px`; guarded `walk-pace.ts` `Escape` on `!panel.inert` and 60 ms focus fallback on `!panel.contains(activeElement)`; preserved/reset `journeyEl.scrollTop` in `renderBody()` under `.sheet-scroll-all`; wrapped `#whenChip` under `.big-text` and `.jrow-mid` (`white-space: normal`); ran `KANTE.ready(true)` unconditionally on `!opts` and gated `"Leave now"` on `journey.origin && KANTE.base` with `rememberMode('dep')`; preserved error toast in `categories.ts` when `!mod`; restored compact 100 % `.row-board` height with `inset: -13px -8px` tap area.
  - **Web bridge & Android wrapper (`324d2701` / `70489ed` review):** deferred `clearOngoing()` via `pendingStopAck` + `LAYERS.onChange` microtask so native `STOPPED` neither leaks nor races `resume.ts:keep()` (and cleared `STOPPED` at the top of `RemindPlugin.ongoing()` and in `startedFollowing()` when `tripNotice` is off); avoided focusing `#q` on standalone `stopFollowing()` (respecting `platforms.ts` `showUnder()` and falling back to `#menuBtn`); cleared touch-hold state in `LAYERS.replaceAddress()` and reset shortcut dedupe in `window.__openAppLink`; gated `visibilitychange` GPS recovery on `settingsOpened` or `permissions.query('granted')` with silent probe; pruned unused local-asset SW caches on `LOCAL_APK`; skipped `buzzAtStop()` while hidden (unit-tested); moved `SW_CLIENT` to a `private static final` field + cleared `swServer` in `onDestroy()` + `!pageDead` Back guard; locked `followShortRedirect()` to Google Maps hosts with a 2.5 s overall deadline, prepended expanded URL before `trimLen(4000)`, kept Santiago journey-link precedence and added `resolveGen` + renderer-death preservation; cancelled pending alarms on immediate `RemindPlugin.doSchedule()`; initialized `BarometerPlugin.resumed = false`; wrapped `android-bridge.js` `wakeLock` override in `try/catch` with `.catch()`.
- Merged batch 26 (`zurich-stations-3d-26`). **Three more major Swiss stations outside canton Zürich in 3D**:
  Neuchâtel (`8504221`, 32,600/weekday), Lenzburg (`8502119`, 31,500/weekday) and Vevey (`8501200`, 30,400/weekday);
  132 detailed models now (counted from `stations3d/*.solid.js`). All three have swissBUILDINGS3D exteriors (10.2, 3.2
  and 2.2 kB; 428 kB added across 97 added detailed models, 1,326 stations in 5.62 MB). Built without AV (NE and VD require cantonal release; AG AV can be layered onto Lenzburg in a follow-up). None skipped. Worth checking on a phone:
  - **Neuchâtel**: underground Fun'ambule terminus (`8530791`) on level −1 (−4.4 m, five step counts agreeing within
    0.17 m; platforms tagged `train=yes, uic_ref=8530791` so street bus bay `F` does not snap underground), sloping
    Place de la Gare and Avenue de la Gare down to bus bays `A/C/D` (`8571849`, 475.3–477.1 m) and Rue de la Côte up to
    `gare nord` (`8579625`) and the east footbridge (+6.5 m, 0.04 m agreement between south 38 steps and north 6 steps),
    added 5.4 m Place de la Gare link (`10875619692` → `1209598356`) for bus bay `F`, and 0 obstacle crossings left by
    `station3d_clear.py`.
  - **Lenzburg**: east pedestrian/cycle underpass (`way 387163499`, level −0.88 = −3.6 m from open swisstopo terrain at
    both ends) where OSM `step_count=38` (south stairs `387163502`, 6.5 m) and `step_count=44` (north stairs
    `387163466`, 7.5 m) disagree by **2.9 m and 4.8 m** with open terrain (56–59 cm run/step suggests shallow terraced
    steps / landings; verify stair profile on site); Breitfeldstrasse lies 1.0 m lower at the east underpass so north
    ramps draw 14.5–15.7 % vs 10.6–11.4 % real; BehiG track 2's 403 kerb points double back over 746 m for a 374 m edge;
    main underpass (−4.1 m) with lifts and ramps to platforms 1–7 (P 30–P 55); and 1 short (5 m) edge left by
    `station3d_clear.py` beside platform 4/5's ramp well.
  - **Vevey**: elevated embankment platforms 1, 2/4 (BehiG P 55) and MVR narrow-gauge 5/7 (+4.3 m = 386.5 m) above
    street-level Place de la Gare, bus bays `A–G` (`8579174`) and all four underpasses (~382.2 m), plus north-side Rue
    des Deux-Gares and bus bay `M` (`8511667`, at grade with platform 5/7); east underpass platform 2/4 stairs
    (`35424664`, 31 steps = 5.27 m) and north stairs (`35424754`, 34 steps = 5.78 m) read **~0.9 m deeper** than open
    terrain at the mouths (382.7 m S / 382.1 m N; verify whether the east tunnel dips or has shallow exterior steps);
    west underpass dips 1.5 m northwards to Rue des Bosquets tunnel (380.9 m); main underpass ramp `274652893` (37 m,
    11.6 %, cleared wrong `ramp=no`) and lifts `10880428662` (platform 1, bare OSM node 3.5 m from main underpass) and
    `10880426761` (platform 5/7); west bridge/ramp `647503133` onto platform 1 (9.0 % real / 14.8 % drawn across 0→1);
    bus bay `G` linked via Manor parking lanes `32473967`/`32473968`; and 5 short (5–8 m) edges left by
    `station3d_clear.py` along the narrow margins beside platform 2/4's two ramp wells.

## Under way

- Paused cleanly at 135 detailed 3D station models (1,664 generated layouts, 1,329 station exteriors in 5.67 MB), with PR opened from `t3/zurich-3d` to `main` (unmerged) and matching Drive APK built.

## Next

1. The busiest stations in Switzerland still without a model (SBB passenger counts, a weekday):
   Nyon 22,800, Bellinzona 21,900, Yverdon-les-Bains 21,900, Brig 21,400, Solothurn, Montreux, Morges, Frauenfeld, Wil SG, Spiez, Burgdorf, Interlaken Ost; near Zürich also Pfäffikon SZ 18,400 and Ziegelbrücke 12,400. (Zürich Flughafen 55,500 and Schlieren 15,200 wait for data from the site: see their entries above.)
2. Open cadastral survey (`geodienste.ch` `av_0`, verified under `opendata.swiss` free terms): 18 cantons (`AG, AI, AR, BE, BL, BS, FR, GE, GL, SH, SO, SZ, TG, TI, UR, VS, ZG, ZH`) are open and answer WFS `ms:SOSF`; `tools/station3d_av.py` currently registers 6 (`ZH, BE, BS, GE, ZG, AG`), so expanding it covers Olten, Aarau, Lugano, Fribourg, Lenzburg, Schaffhausen, Brugg AG, Visp, and future batches.
3. TalkBack on a real phone: the gestures themselves (swiping through the map region, the 3D view's floors, the hold-to-speed-up in the demo), which the accessibility tree cannot show, plus a native Android widget stop-picker/reconfigure activity.
4. Remove this working note (`docs/progress.md`) before merging `t3/zurich-3d` into `main`.
