# The tour and the first start

Code: `Santiago/Onboarding`. The tour is a full-screen cover: a **film made beforehand with the app's own renderer**, with the app's own words over it. No map, no 3D world and no request while it is up; the map behind it sleeps (`MapPage.away`), and on the first start it is only made afterwards.

**When it comes** (`TourPlan.comesByItself`): by itself once, on the first start after the installation in which the app was opened for itself. A link, a widget, a shortcut or
a share opened it: they get what they asked for, and `LocationCard` asks for the location. Whoever answers that has no tour any more, but in Settings › Take a tour; whoever leaves it open gets the tour the next time.
Who has the app already never sees it unasked, nor does a scene for a picture.

**The pages** (`TourPlan.pages`) are swiped, or gone through with the button at their foot. First one trip from Bern to Zürich, page by page as the app would take one there; then, one question a page, what makes the app one's own. What is answered already does not come.

| | What one sees | What is under it |
|---|---|---|
| `hello` | "Let’s take a tour."; the app's language, if the iPhone has another one | the film: trains in several places of the country, round and round |
| `search` | "Zürich HB" types itself, what the search finds comes in under it, the first is taken (`TourFinds`: the app's own answers) | the Walensee, out of focus |
| `leave` | the next three trains in the app's own rows, with the walk to the station in them (`TourTrips`) | the same |
| `walk` | the guide's own words (`NowHead`), the metres counting down to the platform (`TourReel.metres`) | the film: along the way to the platform |
| `ride` | the message to get off, down from the top as the iPhone shows it, in the words the app sends (`TourMessage`, `TripReminders`), felt as the real one | the film: the train comes into Zürich HB |
| `arrived` | "You have arrived." | the film: Zürich HB |
| `places` | home and work, found with `PlacePicker(role:)` | St. Moritz, out of focus |
| `pace` | pace and stairs; when to leave for the trip's train changes with the pace | the same |
| `ticket` | the travelcard, and what this trip costs with it; none is filled in that nobody said | the same |
| `look` | light, dark or as the iPhone; the whole app goes over to it at once | the same |
| `location` | what the location is for; "Continue" asks the system's question (no "Skip" here, App Store rule 5.1.1) | the same, sharp |

A page's words come into focus one after the other as it opens (`tourEnters`; with Reduce Motion they only fade in). What is out of focus is a small picture blurred once (`TourStill.Size.soft`), so nothing is blurred while the pages move. The message pushes the title and "Skip" down, so that it
covers neither; the page's colour behind them goes along, thicker over the roofs of Zürich (`TourReel.veil`). With very large text the words scroll (`TourWords`, `TourChoice`) and get softer under the dots and the button (`tourEdges`), or on a small iPhone a page of the trip leaves out its note, then its title (`TourScene`); "Skip" and the button stay where they are.

**Skip** on every page but the last, and VoiceOver's scrub, lead into the app at once. The last button opens "Where to?". Whoever was not asked for the location gets `LocationCard`. What was open before the tour is there again after it, a trip over the map too (`AppModel.makeRoomForTour`, `tripWaits`).

**The film** (`TourFilm`, `Resources/Tour/tour-light.mov` and `tour-dark.mov`). Four parts (`TourShot`), of which each page plays its own (`TourReel.span`). The first page's goes round and round, so there is always something on its way; the others stay on their last picture, and the next part comes out of that.

| | |
|---|---|
| `round` | the places of `TourReel.scenes`, from far enough away to see where one is: the Landwasser viaduct, the bridge over the Aare in Bern, the Walensee, Bern’s old town, St. Moritz |
| `walk` | on foot, along the line the map draws, into the station and up to the platform |
| `ride` | the train comes into Zürich HB |
| `arrival` | Zürich HB itself, then up and back: the Limmat, the old town, the lake |

From one place of the round to the next the picture goes out of focus and comes back as the other one (`scripts/tour-round.py`, `TourReel.change`), from the last to the first too: the file's round begins and ends in the middle of that change, so nobody sees where it starts again.

An `AVPlayer` without a sound (the film has no audio track, so music goes on) plays it; what the guide says follows from the film's second (`TourReel.card`), in the reader's language. It stands in the background, and
nothing plays that cannot be stopped. With Reduce Motion and where the film cannot be opened each shot is a picture for as long as it would play. Whose land and houses it shows is said in Settings, with the map's sources, and not over the film.

**Making it again**, when the world, the vehicles or the look of the map have changed:

```
ios/scripts/tour-film.sh [shot …]
```

`scripts/tour-film.json` says where each camera is, second by second: metres along a track, to its right and above it. `TourFilmTests` (it does nothing without a plan) draws every picture with `WorldRenderer`, all
of it at its finest and at four times the pixels, and once more from the sun for the shadows; `TourFilmFinish` adds those, the soft shade where things meet, sky, haze, water, and lamps at night. It runs on the
Mac, without a simulator. A picture is only taken when all of its ground, houses and stations are there; what does not come within five minutes ends the run, so no hole gets into the film. Broken off, the script
goes on from the last finished shot; under 14 GB of free disk it stops. `ONLY="walk ride"` before it draws only those and joins nothing yet. Each picture is drawn a little wider than the film and cut, so that a lake and the soft shade are right up to its border. The land keeps one shape for the whole shot (`LandTree.path`): each tile is as fine as the nearest place the eye comes past asks for. Before every picture it asks for `santiago-ios-locks/quiet-lock` (in `$TMPDIR`): whoever measures on the same Mac holds that lock, and it waits. All is 10 bit from the renderer to the file, with a very light grain, or the sky would have steps. `isFilm` in the world's parts, `WorldUniforms.forward`, `sink` and `bareCliffs` (no lines of the map on cliffs and lakes) are for it alone. The film and its pictures together stay under 30 MB.

So close to the ground some things are too coarse on the map, and the film builds them itself (`FilmSet`, `set` in the plan): a levelled bed with sleepers and rails by the Walensee, and the snow beside it; the mouth
of the Landwasser tunnel. `FilmHouses` puts windows into the houses' walls, at night some of them lit: how many and which is made up. A platform's white line goes round softly where the station's data has a
corner (`StationPart.isFilm`). Every train is there in its whole shape, however many there are (`TrafficPart.isFilm`). The Giruno is one of its own, too (`scripts/vehicles/film.py`, kept with the film's
files, never in the app): its nose is smooth and what is painted on it are areas with exact borders, where the app's has a picture of 40 pixels a metre. Its windscreen mirrors the sky and the edge of a roof, and its paint shines a little (`shining` in `ModelShader`, materials 4 and 5: no vehicle of the app has them). Rails have a bright running surface, a head, a web and a foot (`WorldStationMesh.steel`, `FilmSetPart`), and go round without a corner (`WorldStationMesh.rounded`). `lamps` in the plan says where a train's lamps are. The driver sits in the dark. The lakes mirror what stands behind them. Of the cableways those on the mountains behind St. Moritz are there, with the app's own ropes and masts. None of it is in the app's map.

**What is in it is true.** The stations, the line and its bridges are the data's, the trains the ones of `fleet.json`. The trains of `TourTrips` are the timetable's direct ones from Bern to Zürich HB: IC 8 or IC 81 at two past and IC 1 at 31 past, from
05:29 to 23:31, with their platforms (`TourTrips.timetable`); with 560 m to the station at the pace that is set. The trip is made with one train on every page: the next IC 1 from platform 8, where the film walks to (`TourTrips.trip`); the page
"Know when to leave." has it first and the two after it. What it costs is the app's own answer for this train (`TourTrips.fare`, transport.opendata.ch: CHF 56 from 13 December 2026 on): look again when fares change.
Checked with transport.opendata.ch for Monday 28 December 2026. Look at them again when the timetable changes in December.

Scenes: `tour`, `tour-page:<page>`, `tour-page:hello/3.5` and `tour-page:walk/4` (that second of the page's part there), `tour-page:ride/3/done` and `tour-page:search/done` (what the page does by itself is done), `tour-play` (all of it by itself, for a recording:
`dev.sh shot tour-play tour.mp4 --film 75`), `tour-meter` (the same, and before it the map in 3D turned round once: frame times, the main thread's work and
the most memory of each page, in the log and on the screen).

**The walk** (`FilmWalk`, `walk` in the plan) has a run of its own (`tour-film.sh` sees to it, and the tool draws nothing otherwise): the station is cut open along the way, so that nothing stands over it (`clear`, `fades`; `without` leaves out landmarks before it). The way is the app's own route; `way` moves it into the middle of hall and passage, never further than 9 m from the route (`TROUBLE` says so otherwise). Far off only every second, fourth or eighth of its dots is left, and none under an arrow, so that they stay dots. What is still to be walked is seen fainter through the ground, what is walked already is not.

**Nothing comes in while the camera flies.** For the film all houses within 7.6 km are there from the first picture to the last and trees up to 5 km away (`BuildingPart.isFilm`, `TreePart.isFilm`). `level` evens out a square of land where the measured ground goes down into a passage or up under a building left out (`TourFilmLevel.swift`). `TOUR_FILM_ROOM` is the free disk in GB below which the drawing stops, 14 if it is not said.

Tests: `OnboardingTests` (logic), `TourUITests`.

**Smooth.** What a page needs is there before it opens. The rows of "Know when to leave." are laid one after the other from 0.9 s into the first page on, as many as fit (`WhatFits`): built as the page opened, they had frames of up to 0.7 s. `tour-meter:search` enters "Say where to." twice (picture after 24 s) and says how many frames took over 33 ms, when the three longest came and how much of them the main thread worked. Measure while nobody builds.
