# Cableways: ropes, supports and stations

`Resources/Data/Map/cableways.bin` has every cableway of Switzerland for the 3D map: cable cars, gondolas, chairlifts, funitels, drag lifts and ropeways for goods, with each support at its
place, how high the rope lies on it, and how far it hangs to the next one. `CablewayFile` reads it. The stations' buildings are swisstopo's own (`map-3d.md`), and a few halls it does not have yet are from OpenStreetMap's outlines.

```sh
PY=~/Library/Caches/santiago-landmarks/venv/bin/python      # numpy, scipy (docs/landmarks.md sets it up)
PY2=~/Library/Caches/santiago-stations/venv/bin/python      # the same, and what reads swisstopo's houses (docs/world-stations.md)
$PY apps/ios/scripts/make-cableways.py                            # makes the file; asks each source once and keeps it in ~/Library/Caches/santiago-cableways
$PY2 apps/ios/scripts/make-cableway-halls.py                      # then the halls the survey does not have yet; asks OpenStreetMap once
$PY2 apps/ios/scripts/prove-cableways.py                          # checks both; --all lists every line that is off
```

The laser scan comes first, in two steps:

```sh
$PY apps/ios/scripts/cableway_scan.py --part 1/8                  # … 8/8: reads some 270 GB as they come and keeps the 100 MB round the ropes, in …/santiago-cableways/scan
$PY apps/ios/scripts/cableway_scan.py --drags                     # 13 squares round the 8 drag lifts that OpenStreetMap does not have, in …/santiago-cableways/scan-drags
```

In eight parts on GitHub's machines the first took minutes; on a laptop it takes hours. Without its files every rope gets the usual values. Without the second one `make-cableways.py` stops, as it could not tell which of those lifts still stand.
`make-cableways.py --only "Titlis,Säntis"` writes a few lines to look at into the cache folder; the app's file always has all of them.

## From what

| Source | What is taken |
|---|---|
| swisstopo, swissTLM3D (2026-02), `TLM_UEBRIGE_BAHN` | every rope as a line whose points lie on the supports, each with the surveyed height of the **rope** |
| swisstopo, swissALTI3D (height service) | the land below the ropes and where the masts stand |
| swisstopo, swissSURFACE3D (laser scan, 2019 to 2025) | how far the ropes hang, how high they lie on the supports, how far apart the two directions are, which masts are lattices, how much masts lean |
| BAV, *Seilbahnen mit Bundeskonzession* (November 2025) | which lines have a federal licence, their names, the timetable's numbers of their stations, places of supports; its lengths, heights and numbers of supports are what the file is checked against |
| OpenStreetMap | persons in a cabin, how many an hour, how long a ride takes (so how many cabins), supports, and what is out of use; outlines of station buildings that swissBUILDINGS3D does not have yet |
| Reports of remontees-mecaniques.net, named one by one in `cableway-facts.json` | gauge, persons and cabins of the known lines; their lengths and masts only to check |

The survey is what everything hangs on: of the BAV's 599 lines with a licence 577 lie within 25 m of a rope of the survey, and its supports are 2.5 m from the survey's points (the middle one). Where the scan shows the rope, its height on a support and its place across
are the scan's, otherwise the survey's.

## What is measured and what is usual

Of the 818 lines that carry people without snow under them, 638 have at least one span whose sag the scan shows, 59 % of their length in all. For the rest the usual value of the kind stands in: the middle of what the scan shows elsewhere.

| Kind | Lines | Seen in the scan | Weight over pull, 1/m (middle; eight in ten lines) |
|---|---|---|---|
| Cable cars | 314 | 197 | 2.38e-4 (1.9 to 3.2) |
| Gondolas | 134 | 119 | 3.95e-4 (2.7 to 6.5); on two carrying ropes 2.88e-4 |
| Chairlifts | 359 | 314 | 5.49e-4 (3.3 to 9.8) |
| Gondolas and chairs mixed | 9 | 6 | 7.51e-4 (3.6 to 9.5) |
| Funitels | 2 | 2 | 2.55e-4 |

Drag lifts (712) and ropeways for goods (1,071) have the heights of the survey and the usual sag of a rope of their kind.

- **Sag.** A rope hangs by its weight for each metre over its pull, times the span squared, over 8. `cableway_fit.py` looks for the parabola that most of a span's points lie on (both directions, a cable car's carrying rope and not the one that
  pulls below it), and one rope has one pull on its whole way: a span that says something else is not believed. Spans the scan does not show get the pull of the rest of their rope, ropes it does not show the middle of their kind.
- **Masts lean.** They stand about square to the rope, or it would push them over: 2,117 of 7,650 masts could be measured, and in the middle they lean by 0.58 of the rope's slope on them (half of them by 0.40 to 0.75); the file calculates with 0.55 and stores what a mast is off. `lean` is how far the foot is from the head, `foot` the land there. Masts the scan does not show well lean by that part of the rope's slope. Drag lifts and ropeways for goods stand upright.
- **Usual, not measured**: the gauge where no scan shows both ropes (6.1 m for gondolas, 5.6 m for chairs, 8 m for cable cars), persons where OpenStreetMap has no number, cabins of lines without a known capacity (one each 90 m, chairs 30 m), and
  the kind of a mast in the scan's gaps (a tube; a lattice for a cable car's over 14 m). `isMeasured` is false for a line of which a support is made up.
- **Pulled tighter.** Where the usual sag would bring what hangs on the rope into the land, the rope hangs as much less.

## What is not drawn

130 ropes of the survey are left out, and `make-cableways.py` prints them:

| Why | Ropes |
|---|---|
| The survey itself marks them as out of service | 69 |
| OpenStreetMap has them as disused, abandoned or razed | 36 |
| Moving carpets: there is no rope | 19 |
| Drag lifts that OpenStreetMap lacks and whose masts the laser scan does not show (3 others that it shows stay; so would one whose place has no scan) | 4 |
| Replaced by a newer line, which is drawn: Greppon Blanc 3 and Les Chottes by La Meina – Greppon Blanc | 2 |

The timetable has the last word: `prove-cableways.py` fails when a ride of it runs between the ends of a rope that was left out. None does.
Wiler – Weissenried (since 13 December 2026) and La Meina – Greppon Blanc are newer than the survey and come from OpenStreetMap, with the land's heights and usual masts. Lines that are only planned or being built (Breitboden – Rosenritz) are not drawn.
13 lines of the BAV's have no rope: they are closed, replaced, or a second entry for one that is there.

## The file

`cableway_file.py` writes and reads it, to the last bit as `CablewayFile.swift` does; what each column is stands at its top. What can be calculated is not stored, only how far it is off: a support lies on the straight line between the stations, a rope hangs by its pull, a mast leans by
its rope. With xz that makes 148 KB for 2,601 lines and 21,538 spots; reading takes about 20 ms on a Mac.

`line(near:_:)` finds the line a ride takes between two stops of the timetable: the one whose stations are nearest to both, at most 350 m from each (a stop may be on the building, at its door or at the next lift), or one that halts at a support within 60 m (Belalp, Bluematt). Drag lifts are never one, a ropeway for goods only where no line for people is.
`lines(near:_:)` gives all of a ride's lines in order: the timetable has some rides over two or three ropes, one of which begins within 150 m of where the last one ends (Lenk – Leiterli; Adelboden – Sillerenbühl has three), and each is ridden from one of its stations to another.

Stations in the middle of a line, where cabins go through a hall without stopping the rope, are `station` too; 15 that no source names were found by the roof the rope goes through.

## How they are drawn (`World/Cableways/`, `World/Model/Cableway*.swift`)

`CablewayRope` is one line in space: over its supports, with the sag between them, in straight pieces that are nowhere more than 0.2 m off the curve. What is drawn of a rope and what hangs on it are the same pieces, so a cabin's grip is always on its rope.

Usual, and nowhere measured, beyond what the file itself has as usual:
- how stout a mast of its height is (a tube 0.3 m + 1.15 % of its height in radius at the foot, at most 1.3 m, two thirds of that at the head), how a crossarm, its sheaves and a tower's bars look;
- how thick the ropes are (carrying ropes 52 mm, hauling ones 26 to 42 mm) and how far apart those of one direction hang (0.8 m; a funitel's 3.2 m);
- on which of the two ropes a direction goes: on its right, as on roads. No open data says which way round a rope runs.

**Supports** (`CablewayMesh`) are made of nothing but straight bars of 32 bytes, square or round; the graphics chip makes their triangles (`CablewayShader`: 12 a square one, 24 a round one).
- *Tube*: a tapered round mast, crossarm, a train of sheaves under each rope as steep as the rope is there, the frames that lift the rope off.
- *Lattice*: four legs that come closer to each other, crossed bars in fields as high as wide, an arm of its own with struts, saddles for the carrying ropes. A 3S's masts are drawn so too, also where the survey calls them tubes: nothing of 50 to 63 m that carries two ropes for each direction stands on one leg.
- *Portal*: two masts and a beam. *Rock*: a low block with saddles. *Bend*: nothing stands there.
- *Station*: only the wheel the rope goes round and its column, at both ends of what goes round. The house is swissBUILDINGS3D's; the rope ends in it. Where that has none yet there may be a hall, below.

A mast stands about square to its rope, as real ones do (`lean`: how far its foot is from right under its head, `foot`: the land there; so the first one of the Säntis is 58 m long, though its rope is 68 m above the land below it), its crossbars level, turned to halve the angle the line makes. Where that foot is, `make-cableways.py` finds in two rounds: the lean for the height over the land below the head, and again with the land there. At a cliff these jump from its foot to its rim and back, so where they are still more than 3 m off, the mast goes down from its head, leaning as it does, to where it meets the land first, and stands a metre in from the edge. That is so at 3 of 7,650 masts: Wolfenschiessen – Brändlen, whose head is some 3 m out over the edge of an 80 m cliff (its mast is 7 m tall and stands on the rim, not a tower of 26 m on its wall), Biasca – Val Scura (15 m) and Stechelberg – Mürren (26 m). Their heads and ropes are where they were measured. It goes 8 m into the ground as that was measured, so nothing has to wait for the land or move when it gets finer.

**Legs on steep land** (`CablewayFeet`, `cableway-feet.txt`, made by `make-cableway-feet.py`). The four legs of a tower stand up to 14 m apart, and the land is not the same under each: two legs of one tower end more than 2 m apart in height at 381 of the 710 towers of the file, more than 21 m on the steepest slope (Gant – Hohtälli). `cableways.bin` has the land in the middle between them only. So the script follows each leg down from the head, as it is drawn, to where it meets swisstopo's land, and the app has these four heights for each tower (22 KB). Every leg goes down to its own footing, whose head is half a metre above that land and which goes 4 m into it; the crossed bars begin at the lowest leg, and the land hides them on the other side.
A tower with two legs more than 22 m apart would stand over the edge of a cliff, and the script stops there. Under a round mast the land is 5.9 m lower on one side at most (Ice Flyer), under a portal 2.4 m: there the 8 m of concrete are enough. `prove-cableways.py` measures all of it again.

**Halls** (`CablewayHall`, `cableway-halls.txt`, made by `make-cableway-halls.py`). Of the 665 stations of the timetable's lines (cable cars, gondolas, mixed ones, funitels; a building may be several) 39 have no house of swissBUILDINGS3D within 6 m of the rope's end: they are newer than the survey, or an open platform, or the house is a little further off. For 13 buildings OpenStreetMap has the outline, and these get a plain hall: Stechelberg's new valley station, Weglosen, three of Flem Xpress, Grillesses and Le Bâté, Hüttenberg, Mont Gelé, and four small or foreign ones. Walls stand on the outline, the roof is flat, and where a rope goes in the wall is open as wide as a cabin needs; under a roof without walls no post stands in its way. Where the rope climbs so steeply that it leaves above the wall, as at Stechelberg, the roof is open there instead. The roof's strips reach 3 cm into each other: the file keeps whole centimetres, and between strips that only touch faint specks showed. What the survey has of such a building already is left out of it (Stechelberg's older half).
- *Known*: the outline (OpenStreetMap), the land under it (swisstopo), the height of the rope.
- **Assumed**: the height of the roof, which nobody measured. It is as far above the rope as in the middle of the stations the survey has: 5.7 m at a cable car's large ones, 4.3 m at its small ones, 3.5 and 2.1 m at a gondola's.
- They are the same bars as the masts, one support more on a line without ropes: 958 bars in all, seen to 5.5 km, no draw of their own.
- The other 26 have no outline either and stay as they are, among them Oldenegg, Schneehüenerstock, Matze's upper station and the valley station of Wiler – Weissenried.
- **When the survey has one of these houses**, `prove-cableways.py` fails until the script has run again, which then leaves that hall out.

*Drag lifts and ropeways for goods* are two in three lines, and nobody looks for them from afar: fewer bars, in full from half as far, and masts and ropes to 2.5 km only.

**From near and from afar.** Within 900 m (a lattice tower 1.7 times that) all bars are drawn, beyond it a mast is one or two, a tower its legs and every other cross. Small bars get thinner until nothing is left before they are left out, and none is ever thinner than most of a pixel. Masts are seen to 7 km (4 km with lighter land), low ones less far (900 m and 180 m more for each metre they are high, a tower 300 m), those of drag lifts to 2.5 km at most. Each fades over the last quarter of its own way (`CablewayMesh.Beam.reach`); a crossarm is as large as it is until the simpler mast takes over.

**Ropes** are lines of their true width that always face the eye. Thinner than a pixel they stay a pixel wide and get paler instead, by less than they are thinner (to the power of 0.6; over the light map, where a pale line is lost on white land, 0.45 and in a darker grey), and fade between 3.5 and 7 km: no flicker, no gap, and not fat from afar.

**The map's own line.** The flat map paints cableways on the land as dark lines (`l2_public_transport_aerialway`: cable cars, gondolas, chairlifts). In 3D the ground's near pages leave out each that one of our ropes goes along (at least three of five places within 25 m of it, `GroundDrawing.roped`); what the file does not have, such as lifts beyond the border, stays painted. From level 13 on up (`GroundPages.cableways`), some 13 km away and more, the pages have them as ever. Between the ropes' end and there a cableway (a drag lift only where the ski map has it) is one thin line at the height of its ropes (`CablewayMesh.Corner.mark`): it comes from 1.5 to 4.5 km as the ropes go, and goes where the coarse pages begin. So on the way out ropes become a line in the air and that one on the land, one fading into the other. Over the photos it is the same line, and nothing takes its place beyond.
The ski map's own grey line of a lift (`SportMapLayer`) lies on the land, so beside its ropes in the air it would be a second line. One takes over from the other: from afar the lift is that line and its ropes are not drawn, between zoom 13.5 and 14 (a drag lift's, whose ropes are seen from nearer only, between 15.5 and 16) one goes as the other comes (`CablewayPart.line(at:isSlim:)`), and from there on there are only the ropes. Masts and the wheels at the ends come and go with their ropes, and a cabin, which is only a mark at these zooms, goes over from the line on the land to its rope (`CablewayRopes.stand`). Right before the tilted land lies flat again, where no cableway is drawn, the line is there at every zoom. A cableway a journey goes on keeps its ropes from afar too, since the journey's own line hangs on them. A lift the file has no rope for keeps its line, and a rope without such a line is there from afar as ever.
**Closed lifts.** Where the ski map knows that a lift is closed (`MapShape.isClosed`) its line is pale from afar and its ropes are from near: three tenths of an open one's. Masts stay as they are; they stand there. The bike map has 272 of its 386 lifts from the same line of OpenStreetMap as the ski map; it asks nobody itself and takes from the ski map which of them are closed (`LiftStates.closed(in:asOf:)`), as long as that one is on and knows. Else, and for all its other lifts, they are drawn as open ones. Where both maps draw a closed lift's line from afar the two pale ones lie on each other: half of an open one's instead of three tenths. `WorldLayer` says once, when the map's lines change, which cableways these are (`CablewayRopes.lifts`), and a bit beside the number of each piece of rope tells the graphics chip: no frame looks anything up.

**One neighbourhood instead of squares.** Bridges are drawn in squares, one draw each; that would have cost cableways 30 draws and more in a ski area. Here all lines within 9.4 km, and of those up to 17.4 km the one line they are from there, are one piece of memory, made in the background and anew when the camera has gone on by 1.2 km. In each frame the masts and the pieces of rope in the picture are chosen, and that is **four draws**, however many lines there are.
Measured on 26 December 2026 (an optimised build on a Mac, 132 cameras at each place, zoom 12 to 17): 4,384 triangles at most round Zermatt, 4,912 round Verbier, 3,620 round Laax; choosing them takes the main thread 0.003 to 0.004 ms, 0.047 ms at the very worst of all runs, and nothing where no cableway is near. Making a neighbourhood takes 1.5 to 3.2 ms in the background.

## What hangs on them (`CablewayRide`, `CablewayWay`, `RideHeights`)

A ride of the timetable's mode cableway looks for its ropes by its two stops (`CablewayFile.lines(near:_:)`), once and away from the main thread (`CablewayRides`). Its way may be a straight line or only roughly the rope's: what counts of it is how much of it is done, and that share of the rope between the two stations is where the cabin is.
Between two stations of a longer line it is that part of the rope; where a ride goes over two or three ropes each has its share by its length. In a station it goes over from one rope to the next within 12 m, or as many as the two are apart.

- **Height**: the rope's, less the cabin's arm (`CablewayArm`: from the floor to the grip, as each model has it; 6.4 m for a plain one). Where the cabin is a box a dark bar goes from its roof to the rope; a model has an arm of its own, and no bar (`Traffic.Coach.isBar`). It is level, turned as the rope goes, and has no shade under it.
- **Side**: on the right rope of its direction (`VehicleLayout.Held.rope`). On the flat map it stays on the timetable's way as ever; when the map is tilted it glides over within half a second, as buses do to their decks.
- **Badge, camera, journey**: the badge stands over the cabin; the camera that follows a cabin goes along at that height ([map-3d.md](map-3d.md), "Along with something"), where before it looked at the ground up to 200 m below. Rock beside the valley makes it go back once and come near again, not to and fro (four lines over the finest land, eight directions, zoom 15 to 18: at most one step of zoom, beside the cliff of Mürren); the journey's line of such a ride goes on the rope (`WorldWay.rope`).
- **No rope known**: of the timetable's rides by cableway only Cuolm Sura – Piz Mundaun, whose upper stop is in the wrong place. Such a cabin does not glide along the ground: it goes straight from station to station on a taut line that clears what sticks out of the land, its floor some 9 m above that away from the stations (`CablewayRope.init(taut:_:over:)`). That height is an assumption; no rope or mast is drawn there, and the line of a journey lies on the land.
- **Lifts are none**: the two lifts of the timetable, Matte in Bern and Hammetschwand, are the only ones it calls so (route type 1303); all 302 lines on ropes are cableways there (1300). They stay on the land as before.
- **Trees** (`CablewayLanes`): the scan has the cut lane nearly everywhere. Of 16 lines through woods crowns reach into the cabins' way at eight, at six of these only one to five, at the two of Kriens–Fräkmüntegg a hundred; how wide a crown is was never measured. Under a cabin's way none is drawn higher than 1.5 m below its floor.

**Cabins that are not in the timetable are not shown.** A gondola lift that runs has cabins all along its rope, and the file knows how many. But the app does not know of a line whether it runs now: the timetable has no such word for most of them, and the lifts' states (`LiftStates`) are asked for only by those who switch that on. A row of cabins over a lift that is closed would be made up.

## Checked

`prove-cableways.py` fails when one of these is worse than its limit; the numbers are of 25 December 2026.

- **Clear of the land.** What hangs on the rope clears the land on 311 of 313 cable cars, 131 of 134 gondolas, all 359 chairlifts, 7 of 9 mixed ones, both funitels, 699 of 707 drag lifts and 997 of 1,018 ropeways for goods. The worst are Flem Xpress (−2.6 m), Matze (−2.3 m), Charmey (−2.2 m) and
  Gemsstock (−1.7 m), most of them beside a station that lies partly in the hill. The first 30 m beside a station do not count, 45 m for cable cars, 75 m where the station lies in the land's model (Trübsee, Klein Matterhorn, Flem).
- **Clear of houses.** 10 lines touch one, by 3.7 m at most, all at a station's edge.
- **Masts on the land.** 99 of 100 feet are within 0.70 m of the land, the farthest 8.2 m. Masts are 7 to 48 m tall for cable cars (the tallest 94 m), 7 to 30 m for gondolas (66 m), 6 to 18 m for chairlifts (39 m).
- **Against the BAV.** 590 of its 599 lines are found by their stations. The length along the rope is within 2 % for 406 of 493 and 0.6 % longer in the middle; the height difference within 10 m for 415 of 424; the number of supports within 2 for 382 of 431. The farthest off are typing errors in the BAV's list (Unterbäch – Brand is 130 m long there, with 365 m of height).
- **Against the timetable.** 334 of its 337 rides by cableway have their rope, 12 of them over two or three lines. The other three are the lifts at Bern Matte and Hammetschwand, and Cuolm Sura – Piz Mundaun, whose upper stop is in the wrong place (its line is there).

## Known ones

36 lines are checked against what is published about them, each with its source in `cableway-facts.json`. The length is within 2 % for 32 of the 35 that have one published; the farthest off are Reusch – Oldenegg and Weglosen – Seebli (3 % longer here).

Heights of masts along the mast, in metres (a mast leans, so that is more than its head is above the land):

| Line | Published | Here |
|---|---|---|
| Säntis (Schwägalp – Säntis) | 55, ? | 59, 31 |
| Stanserhorn CabriO (Kälti – Stanserhorn) | 41.61, 30.48, 22.48, 18.01 | 43, 30, 22, 19 |
| Matterhorn Glacier Ride I | 43, 47, 40 | 45, 50, 48 |
| Eiger Express | ?, ?, ?, ?, 60, ?, ? | 47, 54, 49, 62, 61, 18, 28 |
| Männlichenbahn (Grindelwald Terminal – Männlichen) | tallest 38 | 34 |
| Trockener Steg – Klein Matterhorn | tallest 45 | 46 |
| Furi – Trockener Steg | tallest 54.5 | 55 |
| Gant – Hohtälli | ?, 94, ? | 46, 94, 57 |
| Lauterbrunnen – Grütschalp | ?, ?, 48, ? | 26, 41, 48, 21 |
| Corvatsch II (Murtèl – Corvatsch) | 21, 24 | 20, 27 |
| Bettmeralp – Bettmerhorn | tallest 32.66 | 36 |
| Saas-Fee – Felskinn | 25, 35, 65, 40, 65 | 29, 39, 64, 40, 64 |
| Grindelwald – Pfingstegg | 36 | 35 |

## Open

- **Säntis** is being rebuilt. The survey, the BAV and OpenStreetMap still have the old line with its two supports; the new one has a single support of 43 m. Its opening was planned for 17 December 2026 and called off; there is no new date.
- **Glacier Ride II** has one support by its published data and none here: OpenStreetMap has none, and the survey only has two bends of the rope, 32 and 38 m from the stations, which count as part of them.
- **76 supports on 52 lines** are made up, at the place where the land comes nearest and as high as is usual: 44 ropeways for goods and 6 drag lifts whose straight rope would go through the land, and the two lines that are newer than the survey.
- **The scans are of 2019 to 2025.** A line built after its scan has the usual sag and lean.
