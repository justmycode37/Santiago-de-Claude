# The tour and the first start

Code: `Santiago/Onboarding`. The tour is a clear full-screen cover over **the app's own map**: no second map, no second 3D world, no request the map does not make anyway.

**When it comes** (`TourPlan.comesByItself`): by itself once, on the very first start after the installation, if the app was opened for itself. A link, a widget, a shortcut or
a share opened it: they get what they asked for, `LocationCard` asks for the location, and the tour stays in Settings › Take a tour. Who has the app already never sees it
unasked, nor does a scene for a picture.

**The pages** (`TourPlan.pages`) are swiped, or gone through with the button at their foot. What is answered already does not come.

| | What one sees | What is under it |
|---|---|---|
| `hello` | the name, one sentence; the app's language, if the iPhone has another one | the flight from the old town down to the station with the live trains (`TourFlight`, 4 s, then 20 s slowly round it) |
| `search` | "Zermatt" types itself, three journeys come in | paper; the film's first moment waits behind it |
| `guide` | the guide's own words (`NowHead`) on glass; pause, play, again | the film: a walk, one stop on tram 9, a walk (`DemoTimeline`, 22 s) |
| `explore` | the tabs, to be slid to Explore; then a place to go to, as that page has it | the town; a photo |
| `places` | home and work, found with `PlacePicker(role:)` | paper |
| `travel` | travelcard, walking pace, stairs; nothing is filled in that nobody said | paper |
| `location` | what the location is for; "Continue" asks the system's question (no "Skip" here, App Store rule 5.1.1) | the town |

**Skip** on every page but the last, and VoiceOver's scrub, lead into the app at once. The last button opens "Where to?". Whoever was not asked for the location gets `LocationCard`.

**The stage** (`TourStage`). `MapModel.lend(keeping:)` takes everything off the map but the vehicles and keeps what was there; `takeBack` puts it back. Camera, tram and "you" are pure functions
of the seconds a display link counts; it runs only while something moves, so nothing is drawn in the background or under a page that stands still. The flight begins once the
map is whole (`MapModel.isWhole`); until then the picture of the same view lies over it. Live vehicles are seen on the first page only (`LiveVehiclesStore.makesWay`).

**Pictures instead** (`TourStill`): with Reduce Motion, without a network and in Low Data Mode the pages have a still each. They are of the app's own map, in
`Resources/Tour`, light and dark. When the map looks different, take them anew:

```
ios/scripts/tour-stills.sh
```

**What is in it is true.** The film's walks and stops are the station model's (`DemoRoute`), its tram has line 9's colour. The three journeys to Zermatt (`TourTrips`) are the timetable's: Bern at
seven past, 07 to 19 h, there at 14 past two hours later; the times are the next ones from now. To Château de Chillon it is Bern at four past, there at two past two hours later. Look at them again when
the timetable changes in December. The photo is by Giles Laurent, CC BY-SA 4.0 (Settings › Acknowledgements).

Scenes: `tour`, `tour-page:<page>`, `tour-page:hello/3.5` and `tour-page:guide/12` (that second), `tour-page:explore/done`, `tour-play` (all of it by itself, for a recording:
`dev.sh shot tour-play tour.mp4 --film 60`).

Tests: `OnboardingTests` (logic), `TourUITests`.
