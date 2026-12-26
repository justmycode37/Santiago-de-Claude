# The tour and the first start

Code: `Santiago/Onboarding`. The tour is a full-screen cover: a **film made beforehand with the app's own renderer**, with the app's own words over it. No map, no 3D world and no request while it is up; the map behind it sleeps (`MapPage.away`), and on the first start it is only made afterwards.

**When it comes** (`TourPlan.comesByItself`): by itself once, on the first start after the installation in which the app was opened for itself. A link, a widget, a shortcut or
a share opened it: they get what they asked for, and `LocationCard` asks for the location. Whoever answers that has no tour any more, but in Settings › Take a tour; whoever leaves it open gets the tour the next time.
Who has the app already never sees it unasked, nor does a scene for a picture.

**The pages** (`TourPlan.pages`) are swiped, or gone through with the button at their foot. What is answered already does not come.

| | What one sees | What is under it |
|---|---|---|
| `hello` | the name, one sentence; the app's language, if the iPhone has another one | the film's best shot, once: the Landwasser viaduct |
| `search` | "St. Moritz" types itself, three journeys come in | paper; the film's first moment waits behind it |
| `guide` | the guide's own words (`NowHead`) on glass; pause, play, again | all of the film, 24 s (`TourReel`) |
| `explore` | the tabs, to be slid to Explore; then a place to go to, as that page has it | a picture out of the film; a photo |
| `places` | home and work, found with `PlacePicker(role:)` | paper |
| `travel` | travelcard, walking pace, stairs; nothing is filled in that nobody said | paper |
| `location` | what the location is for; "Continue" asks the system's question (no "Skip" here, App Store rule 5.1.1) | a picture out of the film |

The picture under `explore` (until the tabs are slid) is St. Moritz, the film's last shot; the one under `location` its first moment in Zürich (`TourStill.platform`). With very large text on a small iPhone a page's words scroll (`TourWords`), the guide's
card leaves its title out if there is no room (`TourGuide`), and "Skip" and the button stay where they are.

**Skip** on every page but the last, and VoiceOver's scrub, lead into the app at once. The last button opens "Where to?". Whoever was not asked for the location gets `LocationCard`. What was open before the tour is there again after it, a trip over the map too (`AppModel.makeRoomForTour`, `tripWaits`).

**The film** (`TourFilm`, `Resources/Tour/tour-light.mov` and `tour-dark.mov`). One journey, the one of page 2, in five shots (`TourShot`):

| | |
|---|---|
| `zurich` | along the platform; the card says the platform, the train and when it leaves |
| `walensee` | near Unterterzen the IC 3 comes along the shore, over it and the lake the Churfirsten, and all of them in the water |
| `chur` | "Get off at Chur", then across the platform to the IR 38 |
| `landwasser` | the train goes over the viaduct and into the tunnel in the rock face, the camera rises |
| `stmoritz` | there: up and away over the lake, the town and the mountains above it, and both in the water |

An `AVPlayer` without a sound (the film has no audio track, so music goes on) plays it; what the guide says follows from the film's second (`TourReel.card`), in the reader's language. It stands in the background, and
nothing plays that cannot be stopped; only the first page's shot has no button, as it ends by itself after five seconds and a half. With Reduce Motion, in Low Power Mode and where the film cannot be opened each shot is a picture for as long as it would play. "© swisstopo, OpenStreetMap" is on every shot, and on every page that lies over a picture out of the film (`tourCredit`).

**Making it again**, when the world, the vehicles or the look of the map have changed:

```
ios/scripts/tour-film.sh [shot …]
```

`scripts/tour-film.json` says where each camera is, second by second: metres along a track, to its right and above it. `TourFilmTests` (it does nothing without a plan) draws every picture with `WorldRenderer`, all
of it at its finest and at four times the pixels, and once more from the sun for the shadows; `TourFilmFinish` adds those, the soft shade where things meet, sky, haze, water, and lamps at night. It runs on the
Mac, without a simulator. A picture is only taken when all of its ground, houses and stations are there; what does not come within five minutes ends the run, so no hole gets into the film. Broken off, the script
goes on from the last finished shot; under 14 GB of free disk it stops. `ONLY="chur walensee"` before it draws only those and joins nothing yet. Each picture is drawn a little wider than the film and cut, so that a lake and the soft shade are right up to its border. The land keeps one shape for the whole shot (`LandTree.path`): each tile is as fine as the nearest place the eye comes past asks for. Before every picture it asks for `santiago-ios-locks/quiet-lock` (in `$TMPDIR`): whoever measures on the same Mac holds that lock, and it waits. All is 10 bit from the renderer to the file, with a very light grain, or the sky would have steps. `isFilm` in the world's parts, `WorldUniforms.forward`, `sink` and `bareCliffs` (no lines of the map on cliffs and lakes) are for it alone. The film and its pictures together stay under 20 MB.

So close to the ground some things are too coarse on the map, and the film builds them itself (`FilmSet`, `set` in the plan): a levelled bed with sleepers and rails by the Walensee, and the snow beside it; the mouth
of the Landwasser tunnel. `FilmHouses` puts windows into the houses' walls, at night some of them lit: how many and which is made up. A platform's white line goes round softly where the station's data has a
corner (`StationPart.isFilm`). Every train is there in its whole shape, however many there are (`TrafficPart.isFilm`). The Giruno is one of its own, too (`scripts/vehicles/film.py`, kept with the film's
files, never in the app): its nose is smooth and what is painted on it are areas with exact borders, where the app's has a picture of 40 pixels a metre. Its windscreen mirrors the sky and the edge of a roof, and its paint shines a little (`shining` in `ModelShader`, materials 4 and 5: no vehicle of the app has them). Rails have a bright running surface, a head, a web and a foot (`WorldStationMesh.steel`, `FilmSetPart`), and go round without a corner (`WorldStationMesh.rounded`). `lamps` in the plan says where a train's lamps are. The driver sits in the dark. The lakes mirror what stands behind them. Of the cableways those on the mountains behind St. Moritz are there, with the app's own ropes and masts. None of it is in the app's map.

**What is in it is true.** The stations, the line and its bridges are the data's, the trains the ones of `fleet.json` (the IC 3 is a Giruno on some days, an IC 2000 on others). The three journeys to St. Moritz (`TourTrips`) are the
timetable's: Zürich HB at 38 past, 07 to 17 h, from the platform of that hour, Chur at 52 past, on at 58 past, there at 55 past three hours later; the page has the next ones from now. The film is the 8:38's (`TourTrips.filmed`): its clocks and the guide's times say so. To Château de Chillon it is Zürich HB at four past, there at two past three hours later (`TourTrips.chillon`; checked for a Monday and a Saturday). Look at them again when
the timetable changes in December. The photo is by Giles Laurent, CC BY-SA 4.0 (Settings › Acknowledgements).

Scenes: `tour`, `tour-page:<page>`, `tour-page:hello/3.5` and `tour-page:guide/12` (that second of the film there), `tour-page:explore/done`, `tour-play` (all of it by itself, for a recording:
`dev.sh shot tour-play tour.mp4 --film 62`), `tour-meter` (the same, and before it the map in 3D turned round once: frame times, the main thread's work and
the most memory of each page, in the log and on the screen).

Tests: `OnboardingTests` (logic), `TourUITests`.

**Smooth.** What a page needs is there before it opens. The journeys of "Say where to." are laid one after the other from 0.9 s into the first page on, as many rows as fit (`WhatFits`), and a letter that types itself draws only the field again: when each letter drew the rows too, the first entering had frames of up to 0.7 s. `tour-meter:search` enters that page twice (picture after 24 s) and says how many frames took over 33 ms, when the three longest came and how much of them the main thread worked. Measure while nobody builds.
