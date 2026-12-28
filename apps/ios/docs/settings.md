# Settings, language, privacy, the clock

Port of `apps/web/src/settings*.ts`, `walk-pace.ts`, `translate.ts`, `now.ts`, and the privacy notice. Code: `Santiago/Settings`,
`Core/AppText.swift`, `Core/Model/AppClock.swift`, `Core/SettingsStore.swift`. Add-ons, events and fares: [addons.md](addons.md);
the tour: [tour.md](tour.md).

## Settings

`SettingsScreen` is a sheet of its own; `app.openSettings(at:)` opens it at a section or a page (`SettingsPlace`). `Settings` (one
JSON value in `UserDefaults`) follows the web's `clean()`: ranges, the five speeds, at least one transport type, stricter access
needs implying the milder ones (`effective`).

What other features read: `map3d`, `twoFingerTurn` (map), `alightBuzz`, `tripNotice` (live), `haptics` (`Haptics.isOn`), `firstPerson`
(3D stations), `mapHidden` (map layers), `lessOutside`, `planOptions` (journeys).

**Adjust to how I walk** (`Model/WalkPace.swift`): location fixes give stretches of walking; the check at the next start moves the
speed to the preset that fits, and `PaceNotice` says so on the home sheet until it is closed. Only a stretch's day, length and
duration are kept, on the device.

**Testing tools** (developer mode): logs a walk (also one drawn on the map, which the simulated location then walks), runs the check,
sets the clock, adds dummy trips. What they report stays in English. Developer mode is in debug builds only (`dev.sh build`, `test`, `shot`): a release build has no
switch for it and reads a stored one as off.

Not ported, because it only makes sense in a browser: `?intro`, `?clock=` and other address switches; "Data saver"; the engine's
address and its on/off switch; the experimental alternative settings (a bar to drag in place of the settings button). "Your route in
3D when tilted" is gone too: the journey's lines lie on the ground ([map.md](map.md)). Satellite is a choice of the map itself (its layers button).

One switch, **Map in 3D**, stands for the web's two (3D buildings, 3D stations): land, buildings and stations stand up together or not at all.

## When the app closes unexpectedly

`CrashListener` (`CrashReport.swift`) hears from MetricKit how the app ended and puts it into a few files on the iPhone (`Model/CrashShelf.swift`, `Application Support/Crashes`, not in the
backup): of a crash the threads and where they were (iOS brings it at the next start), of a long stand-still the same, and of the ends that leave no such report how many there were and why
(too much memory, the watchdog; about once a day). Five crashes and two of each of the others are kept. Nothing is sent. Once there is one, Settings › About has **Share crash report**: one JSON file with all of them, the
version and the map's diary ([map-3d.md](map-3d.md)). A picture of the row: `dev.sh shot settings:about out.png -- -santiago.crash YES`.

To read one, take the `dSYM` of that build's archive (without it there are only numbers: keep the archive of every upload). For each frame, `address` is where it was and `offsetIntoBinaryTextSegment` how far into the
binary: `xcrun atos -arch arm64 -o Santiago.app.dSYM/Contents/Resources/DWARF/Santiago -l <address − offset> <address>`; `binaryUUID` has to be the one `dwarfdump --uuid` says. TestFlight has crashes as well: App
Store Connect › TestFlight › Crashes.

## The clock

`AppClock.now` is the time the app goes by: the phone's, corrected by the engine's answers, or the one set in Testing tools. Use it
instead of `Date()` for anything the traveller sees or that is asked for. After a jump `AppClock.changed` is posted and
`app.clockEra` counts up: stores drop what was loaded for the old time.

## Language

English, German, French and Italian are the app's own (`Resources/Localizable.xcstrings`); the other languages of Google Translate
are fetched when chosen. A change shows at once, without a restart.

- `AppText` holds the chosen table (an `.lproj` of the app, or a folder written from Google's answers). SwiftUI looks `Text("…")` up in
  the language the app started in, so `Design/LocalizedControls.swift` has the app's own `Text`, `Button`, `Label`, `Toggle` …,
  `String(localized:)` and accessibility modifiers, which read `AppText`; Swift prefers them in this module. A view that reads
  one is drawn again when the language changes.
- Where a modifier takes a bare string (`.navigationTitle`, `.alert`, `.searchable(prompt:)`, `NavigationLink("…", value:)`, `Marker` …)
  write `Text("…")`; `SourcesTests` finds the ones forgotten. A word from a table: `AppText.string(key)`. Names, line numbers and
  diagnostics: `Text(verbatim:)`.
- A line of parts ("IC 1 · Platform 7", "Platform 7 → 5"): `Text(line:)`. In Arabic and Hebrew it keeps the order of its parts, whatever letters it
  begins with (`SantiagoShared/Model/LineOrder`; on the Lock Screen `TripNowWords.line`); the text itself stays without marks. Where it may need two lines, `PartsText`: no dot is left at the end of one.
  `check-strings.mjs` finds a `Text(verbatim:)` that puts such a line together on the spot; one that comes ready from a model it cannot see.
- A delay ("+3 min"): `SwissTime.delay` or `shortDelay`, in the widgets `SignedNumber`; a floor ("−1"): `QuayText.level`, `StationLabels.signed`. In Arabic and Hebrew they keep the sign with its number;
  for VoiceOver `SignedNumber.spoken` takes the marks out again.
- The app's page in the iPhone's Settings has a language as well. The later choice counts, wherever it was made (`AppLanguage.sync`, at every start): one made there becomes
  the app's, one made in the app is told to iOS for what it draws itself. "None" there means the first of the iPhone's languages that is the app's own.
- `AppLanguageRoot` sets the locale, the writing direction and UIKit's traits for the whole window.
- **What Google gets**: `Resources/Data/Strings/app-strings.json`, the app's own texts with their gaps as `{1}`, all at once. Never a place, a
  name, an address or anything filled in. `LanguageStore` keeps the answers on the device and asks again only for new texts.
  What does not come is asked for after ever longer pauses (20 s, doubling to an hour), and never offline or out of sight. A text whose answer is
  empty (Google sends some when it is asked much) likewise, but five times at most: then it stays English until the next start.
  So does a text whose answer has a link the text has not.
  Without a connection it says so and stays with the last language. A set of strings files is written elsewhere and moved into place whole; where that fails (a full
  disk) the one before stays in use, and it is tried again like an answer that did not come. The list of texts is read only when such a language is loaded.
- Google sees each text on its own and may take it for something else: "Bay" was the sea's, "Coaches" a team's trainers, "Board 18:02" a
  panel. `ClearerEnglish` (Settings/Model) says what is asked instead; the app's English stays as it is. A new text of one or two words with a
  second meaning: have it translated there and back, and give it a line if it comes back as the other one.
  Used in two places, a text needs a wording that is right in both, or a key of its own: "Lift" is one of a station and never a ski lift
  ("Ski lift", "Mountain lift"), "Start" and "End" are buttons, the ends of a way "Starting point" and "End point".
  What is filled in counts too: "Opens {1}" gets "18:30" and "tomorrow 08:00", so what is asked is "Opens: {1}".
  A button that is a verb alone always needs one ("Save it"): Arabic makes "he saves" of it.
- `TranslationText.tidy`: Hebrew loses the vowel points Google writes over single words, and an empty answer counts as none.

`node scripts/build-string-catalog.mjs` after a build takes every text of the code into the catalog, fills German, French and Italian
from `shared/i18n/*.json`, and writes `app-strings.json`. `--missing` lists what is untranslated, `--add file.json` takes it back.

German says Sie, in Swiss spelling (ss) with the web's Billett, Velo, Lift and Gleis, and with Add-on and Anlass (the web says Erweiterung
and Event). French says vous and has a space (one that does not break the line) before ? ! : ; and inside « ». Italian says tu ("Tocca la mappa"), also where the web has the
infinitive; the directions of a walk ("Svoltare a destra") and questions ("Eliminare …?") keep it. `scripts/check-strings.mjs` lists every text that breaks
one of these rules, has no translation or lost a value on the way ("%@"), and every text of the code that is not in the catalog yet, also one with values, one handed on by a view of ours
(`scripts/swift-texts.mjs`) and those of the widgets; `scripts/test-logic.sh` fails if there is one.

Where a text is also the web's, a new one takes the web's translation. These stay apart from it, as they do not read right with what the
app fills in or stand elsewhere here: "Arrive at %@" (a place, a platform or "your destination", so "Ankunft: …"), "your destination",
"%@ to %@", "%@ ski lifts", "%@ mountain lifts", "%@ is across the road.", "You're at %@.", "You're looking at %@.", "Your %@
leaves from %@, not from this stop.", "Continue", in German "Restaurant", in Italian "Done", "Available" and what is told to do.

## Privacy

`PrivacyScreen` says what stays on the iPhone, what the engine gets and every other host. **A new host in the code belongs there**
(`PrivacyNotice`): `SourcesTests` fails until it is.

Who is responsible, a "Contact" row in Settings › About and how to have a shared journey deleted come from `Model/AppContact.swift`. It is empty until the
people who publish the app fill it in: until then none of the three shows, and `dev.sh archive` warns.

Every host the app asks by itself (read in the code, December 2026). The App Store's answers ([app-store.md](app-store.md)) rest on this list.

| Host | When | What goes there |
|---|---|---|
| our own, the address in `shared/server.json` (reached through Tailscale) | always | searches with the position or the map's middle; exact start and end of journeys and walks, with the settings they are planned with; the exact position off the route and for "Already on board?"; from 17:00 to 04:00 with the app open and Home set, the exact position with Home for the last way home, every ten minutes and every minute when it is near, and where an open journey goes that arrives in the evening ([now.md](now.md)); the view for live vehicles; stops, trips and trains looked at; a tapped point; a journey that is shared, kept for 400 days |
| justmycode37.github.io | always | which files: places around the map's middle, station models, ski and bike areas, event pictures, the camera's photos to compare with (squares of about 2 km) |
| vectortiles.geo.admin.ch, wmts.geo.admin.ch | the map; satellite | tiles in view, about 2.5 km around you and along a followed journey, for when there is no network |
| 3d.geo.admin.ch | the map in 3D (not on every branch yet) | tiles of land, buildings and trees in view |
| api3.geo.admin.ch | Hiking on; or a search our server does not answer | the search, the view, a hike's path for its height profile |
| transport.opendata.ch | a journey is opened | `connections` and `fare`: first and last station, day, time, then that connection |
| | a train's coaches or how full it is are looked at, and ours does not know | `formation`: trip and day. `stationboard`: boarding station and time |
| commons.wikimedia.org, upload.wikimedia.org, thumb.wikimedia.org, a place's own website | a place's photo; the camera's; Explore's that are not in the app, as they are shown (not in Low Data Mode) | which picture; Explore's tell what is suggested near you, and the app's name and version |
| photon.komoot.io | our server does not answer | the search and the map's middle to about 100 m; a tapped point to about 1 m |
| api.openstreetmap.org, www.wikidata.org | places found without our server | which places |
| liftradar.eu | Lift busyness on; or "Check which lifts are open" tapped in Ski day, for that area | which ski areas |
| a lift company's website | its piste map is opened | which picture |
| translate.googleapis.com | another language than the app's four is chosen | the language, the app's own texts |

An event's text is translated by iOS (`translationPresentation`), not by a request of the app; Apple promises "on the device" for `TranslationSession`, not for this sheet, so no
text says so. Links (sbb.ch, maps.apple.com …) open only on a tap.

## Acknowledgements

`AcknowledgementsScreen` lists whose data, photos, models and code the app ships or shows (`Model/Acknowledgement.swift`); **what comes new belongs
there.** What a thing is used for is translated; names, notices and licences are not. What the licences ask for (read December 2026):

| | Asked for | Done by |
|---|---|---|
| Apache 2.0 (YOLOX, DINOv2) | the licence's text, the notices kept, changes said; none of the projects has a NOTICE file | the text in `Resources/Data/Licences`, the copyright lines, "converted to Core ML and made smaller" |
| Apache 2.0 with Runtime Library Exception (SwiftProtobuf) | nothing for an app that embeds it | named all the same |
| ODbL 1.0 (OpenStreetMap) | credit with a link to openstreetmap.org/copyright, the licence for what is made from it | its page, and "© OpenStreetMap contributors" beside places |
| CC BY 4.0, CC BY-SA 4.0 | author, licence with a link, changes said | its page; the camera's reference photo has author and licence with it |
| opentransportdata.swiss, swisstopo | the source named | their pages |
| Google Translate | that translations are automatic and by "Google Translate" (its exact name), with a link | the note under the languages, and its page |

`dev.sh shot settings-credits:YOLOX` shows one of them.

## Tests

`ClockTests`, `LanguageTests`, `SettingsTests`, `WalkPaceTests`, `SourcesTests` (on the Mac: `scripts/test-logic.sh`); in the simulator: `LanguageLookupTests`.
