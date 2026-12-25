# Cableways: ropes, supports and stations

`Resources/Data/Map/cableways.bin` has every cableway of Switzerland for the 3D map: cable cars, gondolas, chairlifts, funitels, drag lifts and ropeways for goods, with each support at its
place, how high the rope lies on it, and how far it hangs to the next one. `CablewayFile` reads it. The stations' buildings are swisstopo's own (`map-3d.md`).

```sh
PY=~/Library/Caches/santiago-landmarks/venv/bin/python      # numpy, scipy (docs/landmarks.md sets it up)
$PY ios/scripts/make-cableways.py                            # makes the file; asks each source once and keeps it in ~/Library/Caches/santiago-cableways
$PY ios/scripts/prove-cableways.py                           # checks it; --all lists every line that is off
```

The laser scan comes first, in two steps:

```sh
$PY ios/scripts/cableway_scan.py --part 1/8                  # … 8/8: reads some 270 GB as they come and keeps the 100 MB round the ropes, in …/santiago-cableways/scan
$PY ios/scripts/cableway_scan.py --drags                     # 13 squares round the 8 drag lifts that OpenStreetMap does not have, in …/santiago-cableways/scan-drags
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
| OpenStreetMap | persons in a cabin, how many an hour, how long a ride takes (so how many cabins), supports, and what is out of use |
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
