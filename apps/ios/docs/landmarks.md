# Landmarks: models of the important buildings

The app ships the checked `.slm` files. Their original Python models, including unfinished designs,
are archived in Git at `60fefa782`. To see the example models or rebuild a landmark, run this from the
repository root in a clean checkout before following the instructions below. Restore the whole
folder because some models import parts of others.

```sh
git restore --source=60fefa782 -- apps/ios/scripts/landmarks/models
```

The app build and the kit's size and hash tests use the committed files. Full geometric validation
with `check.py` also needs the restored Python models. New designs can still use the kit here.

![The Bundeshaus in the drawn map, light and dark, among its ordinary neighbours](images/landmark-style.jpg)

**The style comes first.** Shapes as close to reality as possible, colours as in our drawn map: whitish in light mode, grey-black in dark mode. No green
domes, no gold, no coloured shields. A building is recognised by its outline, by depth and by light: the recess of a window, the shade
under a cornice, an arch, a column. What it is made of (copper, sandstone, tile) shows on the satellite map only. The materials do this by themselves
(`kit/materials.py`): **always give the true material**, never one because its grey looks nicer. In dark mode walls and roofs are
at least as light as those of the ordinary neighbours; glass (#323335) lies half-way between the wall
and the ground: a tower's bands and windows must be seen without hunting for them, and the glass must not sink into the ground.

**A façade that is glass all over is a wall.** Material `glass-wall`: the houses' wall tone, one step darker at most, so that its faces are told apart by light
alone; no lines for its floors or posts (`curtain` leaves them out). The dark window tone (`glass`) is for windows in a wall, `door` for doors, `glass-roof` for roofs.

**No drawn lines, calm surfaces.** Real depth is welcome: windows, cornices, columns, arches, the ribs along the edges of a dome. Lines that only look
drawn are not: joints between stones, seams between roof sheets, panel joints, flat mullions, boards. The kit leaves them out by itself (`course` is 0 in every
material, `seam` ignores ribs slimmer than 0.2 m, `curtain` draws fins only from 0.15 m of depth); do not put them back with boxes, strips or changing
tones. A large surface has one tone, and no seam shows between two parts of it.

Close up a landmark must be clearly better than swisstopo's own model of it, also while it is unfinished. If it is not, leave it out.

## Rules

- **`check.py` decides, not the eye.** A model is done when it says PASSED; see the limits below.
- What is left out of the measuring (`IGNORE`) is written down with its reason, and the reason is measured, not guessed.
- Photos are only looked at. Their address, author and licence go into the notes of the model's script and `views/<id>.json`; the pictures stay out of the
  repository and are never a texture. **Nothing from Google Earth, Google Maps, Apple Maps or other closed 3D services**, neither shape nor picture.
- Measurements come from open data, or from published figures with the source named in the script.
- The cache holds at most about 300 MB for each building (it is usually under 30). When a building is done, delete its `photos/`; the crops may stay.
- One Mac with 16 GB of memory: one `make.py` or `check.py` at a time over all working copies, through the lock `lk` below; nothing big left running.

## Set up

```sh
cd apps/ios/scripts/landmarks
PY=$(./setup.sh)                       # Python with its packages, once for all, outside the repository
lk() { lockf -k "${TMPDIR:-/tmp}/santiago-landmarks.lock" nice "$@"; }   # one build at a time: lk $PY make.py <id>, lk $PY check.py <id>
$PY fetch.py <id>                      # or --group 3; measured data for each landmark in landmarks.json
```

Everything shared lies in `~/Library/Caches/santiago-landmarks/<id>/`: `points.npz` (laser scan swissSURFACE3D), `surface.npz`, `ground.npz` (0.5 m rasters),
`above.jpg` (SWISSIMAGE 10 cm), `buildings.npz` (swissBUILDINGS3D with the ids), `photos/`, `report.png`. Each file keeps the origin and radius it was cropped for: after a change of these in `landmarks.json` the other tools stop until `fetch.py <id>` has run again. `--again` fetches anew in any case.

`landmarks.json`: `id`, `name`, `place`, `lat`/`lon` (the model's origin), `radius` (metres of data round it), `group`, and

- `axis: [x, y, turn]`: where the building's own frame lies: its middle, and how many degrees its walls are turned counter-clockwise. Set this first. All tools
  then speak in metres along the building's walls.
- `replaces`: the `gml:id`s of the surveyed buildings that are not drawn where the model stands (`buildings.json`; both sets, `sb3_0` and `sb2_0`, are in there). Only
  what the model really contains, and all of it. The given ones are a first guess: check them.
- `outline: {"against": "scan", "why": "…", "survey_offset_m": [east, north]}` only where the survey itself lies beside the scan: `check.py` then compares the outline with the
  scan, at the same limit, and prints the distance to the survey as a note. Allowed for a **freestanding** building (at a neighbour's wall the scan has no edge) whose offset shows
  the same way in several slices on every side; the numbers say where the survey lies seen from the scan. Without a reason and numbers, or if moving the survey back does not
  bring it nearer to the scan, the check fails. Not a way round a wrong outline.
  `"open": {"terraces": "why"}` in `outline` (alone, or beside the other fields) leaves a part of the model, by the name its script gives it, out of the comparison of outlines
  only: terraces, decks and canopies that no survey draws. It is the only way to say that the survey has no outline somewhere. The scan must have at least 80 % of its top within half a metre (what lies under plants does not count, but at least half must lie open), the closed rest must still pass, and everything else measures it.
- `ground: {"max": 3558, "polygon": [[east, north], …], "why": "…"}` where swisstopo's terrain has a hump inside a hollow building and would poke through its walls: inside the
  polygon (metres east and north of the landmark's origin, like the first two of `axis`) the drawn land is never higher than `max` metres above sea. The tools and the app read
  it. Keep the polygon about 0.3 m inside walls or the edge of a deck, so that no gap opens outside. Never to hide a wrong height of the model.
  `"min": …` (alone or as well) raises the land where it was filled up after the terrain was measured. In the app the step is a slope 0.25 m wide just outside the polygon.
- `rails: 26.2` for a bridge whose model has the rails itself: metres they go from the origin. As long as it stands there a station leaves out its own track so far.
- `great: true` for the three with the big budget. `unsurveyed: "a bridge: …"` where there is no surveyed building.

## Step by step

The order inside each building: **outline and heights, roof, storeys and windows, then ornament.** Stop anywhere and it is still a good model.

1. **Look at the measurements.** `look.py <id> top`, then `look.py <id> 180 --what scan` and the other three sides; `--box` cuts a piece out. Read off the axis, the outline, eaves, ridges
   and tops. The scan has heights to a few centimetres; the surveyed building simplifies, but its corners in the plan are good.
2. **Photos.** `photos.py <id> --category "…"`. Take those that show whole fronts, and one from the air if there is any. Published dimensions, floors, bays, statues: a web search.
3. **Where a photo was taken from.** `picture.py <id> --solve front --photo 27 --points "712,322=0,27.3,571.3; …"` with at least five points whose place the scan gives (corners of cornices,
   ridges, not all on one wall). Good: under 5 px each. From then on `--view front` lays the model over the photo.
4. **Read off the windows.** `picture.py <id> --flat front --wall x0,y0,x1,y1 --z 542,566` straightens the photo onto a wall with a grid in metres.
5. **Write `models/<id>.py`** with `build(b)`; `models/bundeshaus.py` is the example. Look with `picture.py <id> --quick --from 215,30`.
6. **`make.py <id>`** writes the file for the app and tells what is wrong; **`check.py <id>`** measures. Turn the building round: every side, from the air and from the ground.
   Anything pink is a missing face or one seen from behind.
7. Compare with the photos again, with somebody else's eyes: what would tell a local that this is not it? Several rounds.
8. **`picture.py <id> --set <folder>`** makes the four pictures everybody shows: over the photo, twice from above, and dark among the neighbours. Fill in the table at the end.

## The kit

Metres; x to the east, y to the north (of the building's own frame), z in metres above sea. `from kit.build import *`; everything is a method of `b`, documented in `kit/build.py`:

| For | Methods |
|---|---|
| Frames, parts | `at(x, y, z, turn, mirror)`, `part(name)`, `pick(near, middle, far)` |
| Solids | `seam` (ribs along edges, from 0.2 m), `box`, `prism`, `loft`, `morph`, `lathe`, `ball`, `beam`, `tube`, `hull`, `rings`, `flat`, `face` |
| Walls | `wall(a, c, z0, z1, mat, openings)` (outside on the right, going from a to c), `bow` (bent), `Opening`, `twin`, `block`, `pilaster`, `curtain` (glass and slabs of towers) |
| Mouldings | `cornice`, `band`, `sweep`, `raking`, `balustrade`, `rail`, `stairs` |
| Roofs | `roof(outline, z, pitch)`: any outline, one pitch or one for each edge, 90 is a gable; `pyramid`, `dormer`, `chimney` |
| Ornament | `column` (doric, ionic, corinthian), `statue`, `urn`, `finial`, `cross`, `clock`, `flag` |

- **Let solids run into each other** instead of cutting them to fit: faces nobody can see are taken out. But never two faces in the same plane: 5 cm apart or they flicker.
- Bent walls: use `bow`. It is built of flat strips and shaded as one wall; corners on the true arc would leave dark wedges round the windows.
- `check.py` accepts only the notes of the last `make.py` of this very file: run both in one go, under one hold of the lock.
- Close what is open: soffits under eaves, ends of walls, the back of a parapet, the roof up to the tower beside it.
- Three levels: `b.lod` 0 near, 1 middle, 2 far. Most methods leave out by themselves what is too small; own small things go under `if b.lod == 0`. Level 2 is the outline: what is
  recognised from 1 km. Its walls get the tone of their windows by themselves.
- The three levels must keep the same outline, or the building jumps.
- A flat course or plinth between two storeys becomes a plain strip at levels 1 and 2, so the wall stays closed; you need no wall behind it.
- Improve the kit where it lacks something, in its own small commit, and run `$PY -m unittest kit.test_kit kit.test_bridge`. Do not change what others use without need, and never the order of the materials.

## Bridges

The best known bridges are landmarks, too (group 8), each better than the bridge the app builds by itself from the survey's line. The rest is as above; what is different:

- `bridge: {"pieces": ["5D51F25F"], "room": 20}` in `landmarks.json` names the pieces of the survey the model stands for (the first eight digits of their UUIDs, as in `bridges.bin`; `replaces` has the
  same ones) and how many metres beside them the scan is looked at. `unsurveyed` says that no surveyed building belongs to it.
- **The deck lies where the app's line lies.** Trains, buses and walkers take their height from `bridges.bin`, so `kit/bridge.py` reads its lines from the same file and lays the deck on them, with the same
  easing at an end where no other piece goes on. `check.py` allows 5 cm. Only the first 32 bits of an id count there; the other digits are zero where the whole number is not known.
- **The places stay, only the heights are read anew.** `axes.json` keeps the line in plan along which each bridge was measured. A new `bridges.bin` may draw a line from its other end, begin it 2 m later or shift it
  sideways; without that file the piers would move with it. Its heights always come from today's `bridges.bin`. So after a new `bridges.bin`: `make.py` and `check.py` again for all bridges, no new measuring.
  A new bridge gets its entry when its script is first measured: `"<id>": [[lon, lat], …]`, the line the script's AXIS stood for that day. What a script measures along other ways has an entry, too: `"<id>/1+0"` for
  `m.along(1, 0)`. `m.ends(i)` says from where to where way i goes along that line today. What is added in front of a finished bridge goes into its entry as well, and into `ZERO` in `kit/bridge.py`, so that its measures stay.
- **A model goes as far as the bridge does.** Where the survey cuts the deck and a short piece goes on behind, the app would build that one itself, narrower and without parapets: such a piece belongs to the model, up to
  where the way lies on the land. (The app's land has a height every 3 m: behind an abutment it comes up to the way as much as 3 m later than the real one, and the deck goes on so far.) Only where another structure begins (an approach on its own piers, stairs, a slip road) does the model end at it.
- The app's test `aBridgesDeckLiesOnItsLine` compares the deck of every model with the lines of the `bridges.bin` beside it, every 2 m: more than 5 cm is red, and so is a piece the file does not have any more. What a script has in `OFF_LINE` stands there, too, with the same limit and its reason.
- **Under a roof it is dark.** The app has no shadow in there: a floor would shine white between the posts. `m.deck(…, shade=-90)` gives what one walks on a tone of its own (paths and roads, too), beginning 1.5 m or so inside, so that the end is as light as the way behind it.
- **Ends and tones are those of all bridges.** `kit/bridge.py` settles an end as `BridgeMesh.settled` does, over 9 to 24 m; the app lays the road over the land behind it (`apron`) and paints the materials `road`, `road-edge`, `motorway`,
  `motorway-edge`, `ballast`, `rail` and `rail-in-road` (a tram's) with `wayTone`. A model needs no strip of its own there, and is drawn 0.7 m nearer to the eye in depth, so that the land does not come through its last metres.
- **A deck is as wide as the real one, the street behind it as wide as on a map** (Lorrainebrücke: 21.6 m and 6.7 m). The app has the one go over into the other on the land: carriageway, kerbs and pavements run together from the deck's edges to the
  width the ground's picture has (`BridgeMesh.painted`), straight, half a metre on the wider side with every metre, within 8 to 16 m, and the pavements fade there. Where the land beside it falls by more than 20 cm the pavement ends with what is flat. For that `make.py` reads both ends of every way from the finished model (`kit/ends.py`) and
  writes them into the app's list (`ends`: how far the deck and what runs on it reach to the left and to the right, how high they are there over the end of the survey's line, how far the deck goes on beyond that). Its end is found to within 5 cm, as far as the deck reaches in its whole width: beyond a corner that is cut off slantwise there would be a hole. The heights are rounded up to the next centimetre and lifted by up to 3 cm where the deck ends higher beside its middle: what goes on may lie on the deck's end, but the end's cut must not show over it, as a dotted hair across the way.
  An end counts, too, where the survey has a last piece of some two metres and then the land. Where the land covers a deck's last metres the way begins there on the land, up to 8 m before the end, and up to 30 m before a tunnel (`back`: the deck's height there). Behind the end it goes on up a bank. At a tunnel's mouth it ends, which the tunnels' own file knows (`tunnels.bin`); and at a wall, where the land goes up in a step. That can only be told on land that is less than a metre off: on coarser land it ends wherever the land is higher than the deck (`BridgeHills.swift`). Nothing is to be done in a model for it, but its carriageway should reach from kerb to kerb, in its own tone.
  A deck without a painted road would end in a dark rectangle that begins on it. The test `test_a_way_is_painted_up_to_the_end_of_its_deck` looks for that; left out are the Polybahn, which ends in its station, the cycle lane on the Quaibrücke's pavement, and the Spreuerbrücke's end in the dark under its roof, at a museum's wall.
  Tramways in a road have ends of their own, too: over the street the road's strip covers the rails the ground's picture has, so theirs goes on as far as that one and fades with it.
  **With a new `bridges.bin` or a new bridge the list is made again** (`make.index()`, a few seconds): the ends are measured from the survey's lines. A bridge without ends fails in the app's tests.
  `bends.json` says how the street or track runs on behind an end, where that is not the bend it comes in: `$PY bends.py <the folder of make-bridges.py>` reads it from swissTLM3D, once for a new bridge. The app's test `aBridgesDeckGoesOverIntoItsWay` compares all of them with the models.
- `from kit.bridge import Bridge`; `m = Bridge(id)`. Places are (s, o, z): metres along the bridge, metres to its right, metres above sea. `deck`, `arcade` (walls over a row of arches), `rib` (a bent band: an
  arch, a haunch), `pier`, `tower`, `shaft` (a leg that leans), `beam`, `stick`, `rail`, `mast`. `AXIS = [0, 1]` in the model measures along the middle of two tracks.
- `SUPPORTS = (24.5, 71.0, …)` in the model: where the bridge stands on the land, in metres along it. `check.py` looks for what really stands on the land in the model: every one of these within 0.75 m, and nothing else between the first and the last of them. A support goes all the way down: 20 cm over the land there has to be something solid, too. (Before and behind them the bridge comes to the land. Where an end lies on the ground, less than 1.5 m over it, one cannot look through under it: there the model's block has to reach half a metre into the land.)
- `OFF_LINE = {"1C110C85": (0.4, "the reason")}`: where a way of the survey is measurably wrong, the deck may lie this many metres off it; `None` instead of the metres leaves the way out. Better is a right line:
  `apps/ios/scripts/bridge-marks.json` puts a measured one in the place of the survey's, and then the trains and walkers go there, too.
- What is no part of the bridge is left out of its tops and counted in what `check.py` prints: a vehicle on the road or the track, wires over tracks, what lies on a stay and within 0.5 m of the model's, a building beside it
  (class 6 in the scan) and what fewer than eight points show (a lamp, a post). Masts and guard rails, which swisstopo's scans mark by themselves since 2024 (classes 15 and 27), count like the rest. Where trolleybus or tram wires hang over the road, `WIRES = "the reason"` leaves them out of the distance to the scan, too.
- `m.flat = {1: 0}`: way 1 is drawn at the height of way 0 (tram tracks that lie in the road). `AXIS = '0+1'`: two pieces that go on into each other are one line.
- Many bridges are best made on GitHub's Linux machines, eight at once: a workflow that runs `fetch.py`, `make.py --parts` and `check.py` for each id and keeps `<id>.slm`
  and `passed/<id>.txt` as its result is enough, since all of the data is public.
- Piers go 2.5 m into the drawn land. The land counts when faces seen from behind are looked for: nobody sees a pier's open foot through the ground, and from below one looks from 1.7 m over the land,
  as high as that lies there, also in a passage; what shows only from there is not taken out as hidden. The floor of a part called `passage` (the inside of a covered bridge) stays however dark it is there: one walks on it. A thin thing's hole is lost in the mean of all sides, so the largest single place seen from one side counts, too. On a long bridge the rays are up to 30 cm apart, so each such place is measured again with a ray every 5 cm: else a slit of 3 cm counts for a hole. `make.py` names each place.
- A bridge's `foot` in the file is the lowest land under it, not the land at its origin, which may lie far above its piers' feet (Ganter 41 m): by that height
  the app decides from how far it draws the model, and there is the shade near the ground. Whether it is in view the app asks of the box from the model's own lowest point to its top (`LandmarkIndex.Entry.box`). `check.py` wants the model's lowest point at most 10 m under it.
- The houses under a bridge stay: `make.py` writes `"bridge": true` into the app's list for what stands for bridges, and the app then hides no building by its place, only by its number (`LandmarkIndex.Entry.covers`).
- Look with `look_bridge.py <id>`: the scan unrolled along the bridge from the side, `--plan` from above, `--cross 165,172` a slice of it, `--piers --at 20` what stands 20 m under the deck, `--arch` the back of an arch
  as a curve, `--model` with the model's edges over it.
- `python3 scripts/prove-bridges.py` fails when the deck of another bridge runs through a landmark's model that does not stand for it.
  Run it after every change of `pieces` and after every new `bridges.bin`. A piece added later comes last in `m.ways`; `m.deck` without `only=(…)` lays its road over all of them, a short slip road's, too, all along the bridge.

## The limits

| | At most |
|---|---|
| Scan to model | median 0.3 m, 95 % 1.0 m |
| Model (seen from above) to scan | median 0.3 m |
| Outline against the survey (or the scan, see `outline`) | median 0.3 m |
| Each top (spire, cross, corner tower) | 0.5 m |
| How far level 1 and 2 reach beyond level 0 | 0.3 m; upwards 4 cm |
| Faces seen from behind | 0.5 m² near, 1.0 m² middle, the mean of 90 directions |
| … of a bridge, the largest single place from one side | 0.1 m² near, 0.3 m² middle, 2 m² far |
| Flicker (different tones in one plane) | 0.5 m² near, 1.0 m² middle |
| Loose pieces, exclusions without a reason | none |
| A bridge's deck against the line everything runs on | 0.05 m: the first face that looks up, from 2.5 m over the line downwards, and 1 cm beyond each end where another piece goes on |
| A bridge's supports | each one given within 0.75 m, and no other between them |
| Triangles, near / middle / far | 20,000 / 3,000 / 500; the three marked ★ 40,000 / 6,000 / 600; bridges 12,000 / 4,000 / 1,200 (they are long, and the app changes the level by distance, not by size) |

**The budget is a limit, not a goal**: most need 8,000 to 20,000. Several landmarks can stand in one picture, on a phone that also draws the town, and the whole set ships
with the app (under 25 MB for all). Thin first what nobody sees: backs of balusters, undersides, faces of statues, the pieces of round things (`n`).

A building younger than the scan (`check.py` names its year) cannot be measured there: take the official height and plan, name the source in the script, and say so in the table.

## The file: `<id>.slm`

Little endian. `kit/slm.py` writes it, `World/Model/LandmarkFile.swift` reads it.

| Part | Bytes | Content |
|---|---|---|
| Head | 84 | `SLM1`; version, number of levels (UInt16); longitude, latitude (Float64); foot, top, reach (Float32, metres; foot is the ground at the origin, of a bridge the lowest under it); middle (3 × Float32), step (Float32); box, low and high (6 × Float32); number of ids, 0 (UInt16); bytes of the data (UInt32) |
| Level, each | 24 | from near to far: corners, indices (UInt32); error in metres (Float32: 0.03, 0.35, 1.5); places, changes of the look, looks (UInt32) |
| Ids | 16 each | what it replaces, as UUIDs |
| Data | | all levels in one, **from far to near**, LZMA (xz): who needs the far one only unpacks no more than that |

A corner is 12 bytes in the app: x, y, z (Int16; place = middle + step · value), material, shade (UInt8), normal (3 × Int8, 127 = 1), tone (UInt8, 128 = none, a step is 1/250 of the brightness). In the file (version 2) each place and
each look (material, tone, normal) is there once, and a level lies column by column:

| Column | Bytes | Content |
|---|---|---|
| places of the corners | 3 × corners | numbers |
| places | 6 × places | x low, x high, y low … z high, as differences to the one before |
| whether the look changes | corners | 0 or 1 |
| looks of the corners | 3 × changes | numbers, one for each change |
| looks | 5 × looks | material, tone, normal x, y, z, as differences |
| shade | corners | 0 to 63 (× 255 / 63), as differences |
| indices | 3 × indices | numbers |

Places, looks and corners stand in the order in which they are first used. So a *number* is 0 for the next new one, else how far it lies below that; three byte planes, the low bytes first. That makes the files 0.56 of what deflate and plain differences took (all 86: 5.33 → 3.01 MB on
26 December 2026, bit for bit the same models), and unpacking slower: the near level of the largest 5.4 ms instead of 0.8 on a Mac, 1.2 instead of 0.2 for the mean of all, off the main thread. A file may unpack to 4 MB at most (the largest has 1.1): one whose head claims more is turned down before the reader takes memory for it, as one that is cut off or damaged (Apple’s decoder takes its dictionary, 1 MB in our files, by itself). Reading the near level reads the whole stream, so its check sum is compared, too; the two coarser ones stop before.

`Resources/Landmarks/landmarks.json` is the app's list, with place, foot, top, reach, size, `replaces`, `ground` (in longitude and latitude; `LandCut` cuts the app's land so) and the materials. **Only what passed is in it:** `check.py` writes the
sha256 of a file that passed to `scripts/landmarks/passed/<id>.txt`, and the list is made from these (`make.py` and `check.py` do it by themselves). A model built anew is out of the
list until it passes again. Commit the `.slm`, its `passed/<id>.txt` and the list together, and no `.slm` of a model in work. After a merge: `$PY -c "import make; make.index()"`. The numbers in `replaces` are swisstopo's of the day: `scripts/landmarks/check_ids.py` (plain Python) says which of them are gone when it has made its buildings anew. The app hides the plain building by its place then.

**For the renderer**

- x and y are true metres. The world's are those of Mercator's map: multiply by `LandmarkFile.stretch(latitude:)`, or the model is up to 0.2 m off in 100 m. z is metres above sea.
- Drawn map: tone of the material × (1 + tone/250) × the buildings' light (half Lambert, `WorldLook.sunlight`) × (0.5 + 0.5 · shade). `gloss` is for the satellite map only. A plain wall in the open has a shade of 1, so
  it is as light as an ordinary building's.
- `course` is 0 for every material (no joints are drawn); the field stays in the table for old readers.
- The surveyed buildings go (`world.replace`) in the same frame in which the model is first drawn.

## The list

**Group 0: the first two (made with the workshop)**

| id | What | To look for |
|---|---|---|
| `bundeshaus` ★ | Bundeshaus, Bern | parliament |
| `bundeshaus-west` | Bundeshaus West, Bern | the oldest wing (1857), round arches |
| `bundeshaus-ost` | Bundeshaus Ost, Bern | its mirror of 1892 |
| `eth` ★ | ETH Hauptgebäude, Zürich | Semper's building with Gull's dome |

**Group 1: Zürich**

| id | What | To look for |
|---|---|---|
| `grossmuenster` | Grossmünster, Zürich | two towers with their neo-Gothic tops, Romanesque nave |
| `zuerich-hb` ★ | Zürich Hauptbahnhof, Zürich | the 1871 hall and its triumphal arch, the big shed, the entrances; great |
| `andreasturm` | Andreasturm, Zürich | 80 m, five-sided, its upper half shifted over the lower, light bands round every storey |
| `prime-tower` | Prime Tower, Zürich | 126 m, widens upwards, greenish glass |
| `fraumuenster` | Fraumünster, Zürich | one slender spire, Gothic choir |
| `st-peter-zuerich` | St. Peter, Zürich | the largest dial of a church in Europe (8.7 m) |
| `landesmuseum` | Landesmuseum, Zürich | castle-like wings and tower; the concrete addition of 2016 |
| `opernhaus` | Opernhaus, Zürich | neo-baroque front, figures; the addition behind |
| `uni-zuerich` | Universität Zürich, Kollegiengebäude, Zürich | the tower with its dome beside the ETH |

**Group 2: the east**

| id | What | To look for |
|---|---|---|
| `kathedrale-st-gallen` | Stiftskirche und Stiftsbezirk, St. Gallen | baroque twin towers, the abbey round the court |
| `einsiedeln` | Kloster Einsiedeln, Einsiedeln | the abbey church inside the square of the monastery |
| `landwasserviadukt` | Landwasserviadukt, Filisur | six arches, 65 m high, in a curve of 100 m radius into the tunnel |
| `munot` | Munot, Schaffhausen | round fortress with its tower |
| `rapperswil` | Schloss Rapperswil, Rapperswil | castle on a triangle with three towers |
| `saentis` | Säntis, Gipfelgebäude und Sendeturm, Säntis | the mast (123.5 m) and the summit buildings |
| `uetliberg` | Uetliberg, Aussichtsturm und Kulm, Zürich | steel tower on three legs, the mast is separate |
| `kathedrale-chur` | Kathedrale und bischöfliches Schloss, Chur | cathedral and bishop's castle |
| `schloss-tarasp` | Schloss Tarasp, Scuol | castle on its rock |

**Group 3: Basel and the north-west**

| id | What | To look for |
|---|---|---|
| `basler-muenster` | Basler Münster, Basel | red sandstone, two unequal spires, patterned roof |
| `roche-tuerme` | Roche-Türme (Bau 1 und 2), Basel | 205 m and 178 m, stepped white slabs |
| `basel-sbb` | Bahnhof Basel SBB, Basel | the hall of 1907 with its two clock towers, the Passerelle |
| `basel-rathaus` | Rathaus, Basel | red front, tower and bay |
| `solothurn-st-ursen` | St.-Ursen-Kathedrale, Solothurn | early classical, stairs, tower 66 m |
| `goetheanum` | Goetheanum, Dornach | sculptural concrete |
| `messe-basel` | Messe Basel, Halle 1 und Messeturm, Basel | the woven aluminium halls with the round opening; Messeturm 105 m |
| `lenzburg` | Schloss Lenzburg, Lenzburg | castle ring on its hill |
| `spalentor` | Spalentor, Basel | square gate tower between two round ones |

**Group 4: Bern and the Oberland**

| id | What | To look for |
|---|---|---|
| `berner-muenster` | Berner Münster, Bern | the spire (100 m), buttresses |
| `zytglogge` | Zytglogge, Bern | clock tower, spired roof |
| `kaefigturm` | Käfigturm, Bern | gate tower |
| `heiliggeistkirche` | Heiliggeistkirche, Bern | baroque church by the station |
| `kirchenfeldbruecke` | Kirchenfeldbrücke, Bern | two iron arches of 81 m |
| `polybahn` | Polybahn, Zürich | the steel bridge of the funicular from the house at Central over two streets |
| `schloss-thun` | Schloss Thun, Thun | keep with four corner turrets |
| `jungfraujoch` | Jungfraujoch, Sphinx, Fieschertal | the Sphinx on its rock; the research station below stays swisstopo's |
| `schilthorn` | Schilthorn, Piz Gloria, Mürren | the revolving restaurant |
| `oberhofen` | Schloss Oberhofen, Oberhofen | castle in the lake |

**Group 5: central Switzerland and Ticino**

| id | What | To look for |
|---|---|---|
| `kapellbruecke` | Kapellbrücke und Wasserturm, Luzern | the covered wooden bridge with its bend and the octagonal tower |
| `kkl` | KKL, Luzern | the great flat roof far over the water |
| `bellinzona-castelgrande` | Castelgrande, Bellinzona | two tall towers, walls on the rock |
| `bellinzona-montebello` | Castello di Montebello, Bellinzona | castle in rings on the slope |
| `bellinzona-sasso-corbaro` | Castello di Sasso Corbaro, Bellinzona | square castle on top |
| `hofkirche` | Hofkirche St. Leodegar, Luzern | two needle spires |
| `jesuitenkirche` | Jesuitenkirche, Luzern | two onion domes by the river |
| `pilatus` | Pilatus Kulm, Pilatus | the round hotel and Pilatus-Kulm |
| `verzasca` | Staumauer Contra (Verzasca), Gordola | slender arch dam, 220 m high, 380 m long |

**Group 6: the west and Valais**

| id | What | To look for |
|---|---|---|
| `chillon` | Château de Chillon, Veytaux | castle on its rock in the lake |
| `lausanne-cathedrale` | Cathédrale, Lausanne | lantern tower, belfry, rose |
| `geneve-st-pierre` | Cathédrale Saint-Pierre, Genève | classical portico, two square towers, green spire |
| `fribourg-cathedrale` | Cathédrale Saint-Nicolas, Fribourg | one Gothic tower without a spire, 76 m |
| `palais-des-nations` | Palais des Nations, Genève | long classical blocks round the court |
| `grande-dixence` | Barrage de la Grande Dixence, Hérémence | gravity dam, 285 m high, 700 m long |
| `valere` | Basilique et château de Valère, Sion | fortified church on its hill |
| `gruyeres` | Château de Gruyères, Gruyères | castle at the end of the ridge |
| `neuchatel-collegiale` | Château et collégiale, Neuchâtel | castle and church with two spires |
| `rolex-learning-center` | Rolex Learning Center, EPFL, Ecublens | one waving slab with round holes |

**Group 7: stations**

The station building and a great hall that belongs to it. Platforms, tracks and ordinary platform roofs belong to the stations’ own work
(`ios2/world-stations`). `zuerich-hb` and `basel-sbb` are in groups 1 and 3. `replaces` was read off the aerial picture: check it first.

| id | What | To look for |
|---|---|---|
| `bern` | Bahnhof Bern | the main building with its glazed court; the glass canopy on the square is not part of it |
| `luzern` | Bahnhof Luzern | the hall by Calatrava and Ammann & Baumann (1991), the platform hall, the old portal (`DFEB4BC4`) on the square |
| `lausanne` | Gare de Lausanne | the building of 1916 with its great arch, the train hall behind |
| `geneve-cornavin` | Gare de Genève-Cornavin | the front building; the tracks lie beside it on a viaduct |
| `winterthur` | Bahnhof Winterthur | the old building beside the tracks; not the car park over them |
| `st-gallen` | Bahnhof St. Gallen | the neo-baroque building of 1913, the glass cube of 2018 |
| `zuerich-stadelhofen` | Bahnhof Zürich Stadelhofen | the old house and Calatrava’s pergola and canopies along the curve |
| `olten` | Bahnhof Olten | the building between the tracks; check what `F4AAE9AC` covers |
| `biel` | Bahnhof Biel/Bienne | neoclassical, 1923 |
| `fribourg` | Gare de Fribourg | Heimatstil with a clock tower, 1929 |
| `neuchatel` | Gare de Neuchâtel | 1936 |
| `chur` | Bahnhof Chur | the glass roof over the post buses; check which of the small houses belong to it |
| `lugano` | Stazione di Lugano | the old building on the terrace |
| `bellinzona` | Stazione di Bellinzona |  |
| `zug` | Bahnhof Zug | the wedge between two curves, glass and timber |
| `arth-goldau` | Bahnhof Arth-Goldau | the wedge between two lines; the roofs are ordinary platform roofs |
| `thun` | Bahnhof Thun | neo-baroque, 1923 |
| `spiez` | Bahnhof Spiez |  |
| `interlaken-ost` | Bahnhof Interlaken Ost |  |
| `brig` | Bahnhof Brig |  |
| `visp` | Bahnhof Visp | the long new building of 2007 |
| `zermatt` | Bahnhof Zermatt | the houses along the square, first guess |
| `montreux` | Gare de Montreux |  |
| `sion` | Gare de Sion | surveyed as a loose roof (`0FF60571`) |
| `schaffhausen` | Bahnhof Schaffhausen | four pieces in a row |
| `baden` | Bahnhof Baden | one of the first of the Spanisch-Brötli-Bahn (1847) |
| `aarau` | Bahnhof Aarau | the glass front of 2010, four pieces |
| `rapperswil-bahnhof` | Bahnhof Rapperswil | 1895 |
| `zuerich-oerlikon` | Bahnhof Zürich Oerlikon | the old house; first guess |
| `zuerich-flughafen` | Bahnhof Zürich Flughafen | above ground only; the station lies under the Airport Center, `155CB8BA` is a first guess |
| `basel-bad-bf` | Basel Badischer Bahnhof | Karl Moser, 1913, clock tower |
| `locarno` | Stazione di Locarno |  |
| `landquart` | Bahnhof Landquart | surveyed twice, once with a broken id |
| `davos-platz` | Bahnhof Davos Platz | surveyed only as a loose roof (`046E3479`) |

**Group 8: bridges** (see “Bridges” above)

| id | What | To look for |
|---|---|---|
| `langwieser-viadukt` | Langwieser Viadukt (1914) | the first great railway bridge of reinforced concrete: an arch of 100 m on two ribs, slim piers of two legs with bars |
| `wiesener-viadukt` | Wiesener Viadukt (1909) | an arch of 55 m of stone, 88 m over the Landwasser; the footbridge hangs on its southern side |
| `sunnibergbruecke` | Sunnibergbrücke, Klosters (1998) | four pairs of legs that lean outwards, one plane of cables on each side, the bend |
| `salginatobelbruecke` | Salginatobelbrücke, Schiers (1930) | Maillart’s hollow box with three hinges, thickest in the quarters |
| `sitterviadukt` | Sitterviadukt of the SOB, St. Gallen (1910) | the fish-belly truss of 120 m between arches of stone, 99 m high |
| `sitterviadukt-sbb` | Sitterviadukt of the SBB (1925) | five arches of 30 m, the public walk beside the tracks |
| `kreisviadukt-brusio` | Kreisviadukt Brusio (1908) | the open spiral: nine arches, 7 % |
| `grandfey-viadukt` | Grandfey-Viadukt, Fribourg (1927) | seven great arches with columns on them, the walk under the tracks |
| `nydeggbruecke` | Nydeggbrücke, Bern (1844) | a round arch of 46 m; the customs houses are surveyed buildings |
| `untertorbruecke` | Untertorbrücke, Bern (1489) | three arches of sandstone, cutwaters up to the road |
| `eglisau-viadukt` | Railway bridge of Eglisau (1897) | a truss of 90 m over the Rhine, twenty arches of 15 m |
| `ganterbruecke` | Ganterbrücke, Ried-Brig (1980) | Menn’s cables inside walls of concrete, an open triangle beside each pylon, piers up to 150 m |
| `kornhausbruecke` | Kornhausbrücke, Bern (1898) | a lattice arch of 115 m whose two planes lean, five smaller arches, obelisks on the piers |
| `lorrainebruecke` | Lorrainebrücke, Bern (1930) | Maillart’s arch of 82 m under closed walls, which stand back behind the piers |
| `soliser-viadukt` | Soliser Viadukt (1903) | an arch of 42 m, 85 m over the Albula, between ten small ones |
| `luogelkin-viadukt` | Luogelkin-Viadukt, Hohtenn (1913, 1983) | five round arches, two bridges grown into one |
| `zaehringerbruecke` | Zähringerbrücke, Fribourg (1924) | seven arches of 30 m, low between its piers the little Bernbrücke |
| `poyabruecke` | Poyabrücke, Fribourg (2014) | pylons 196 m apart with 56 stays, the windscreens, the roof over the western part |
| `kander-viadukt` | Kander viaducts, Frutigen (1913, 1981) | eleven round arches of stone, beside them the haunched girder of the second track |
| `chaerstelenbach-viadukt` | Chärstelenbach viaduct, Amsteg (1882) | two spans of plate girders over the gorge, small arches at both ends |
| `mittlere-bruecke` | Mittlere Brücke, Basel (1905) | six flat arches of granite, the Käppelijoch chapel on the middle pier |
| `jonction-viaduc` | Viaduc de la Jonction, Genève (1945) | three great arches with rows of slim openings over their feet |
| `bietschtalbruecke` | Bietschtalbrücke, Raron (1913) | an arch of steel of 95 m, 78 m over the gorge, straight and leaning outwards while the track above it bends |
| `baltschieder-viadukt` | Baltschieder-Viadukt (1913, 1988) | arches of stone, and in the middle a girder of concrete of 50 m with a post and two struts |
| `reichenau-hinterrhein` | Hinterrhein bridges, Reichenau (1895, 2018) | the old lattice girder with its gangway, beside it “Sora Giuvna”, a trough on three V of steel |
| `taminabruecke` | Taminabrücke, Pfäfers (2017) | an arch of some 260 m, the widest of a road bridge here, with walls that stand square on it |
| `rheinfallbruecke` | Rheinfall railway bridge, Laufen (1857) | nine arches of stone of different widths, not quite straight, a walk on each side of the track |
| `muensterbruecke` | Münsterbrücke, Zürich (1838) | four flat arches of stone, round noses, eight lanterns |
| `pont-chauderon` | Pont Chauderon, Lausanne (1905) | six arches of concrete on tall piers of stone, a pair of pylons at each end |
| `wettsteinbruecke` | Wettsteinbrücke, Basel (1995) | three flat arches of four ribs of steel on the two piers of 1879; the road falls all the way |
| `pont-bessieres` | Pont Bessières, Lausanne (1910) | ribs of steel between two piers of stone, four obelisks; the metro runs through both piers |
| `quaibruecke` | Quaibrücke, Zürich (1984) | five spans of haunched girders of steel on four low plinths, where the lake becomes the Limmat |
| `teufelsbruecke` | Teufelsbrücken, Schöllenen (1830, 1958) | the old round arch over the Reuss, the wide one of the road above and beside it, with the old road’s and the footpath’s passages under it |
| `gotteronbruecke` | Pont du Gottéron, Fribourg (1960) | a slim arch of concrete high over the gorge |
| `charles-kuonen-bruecke` | Charles Kuonen Hängebrücke, Randa (2017) | 494 m on ropes, which hang 20 m lower than a straight line |
| `triftbruecke` | Triftbrücke, Gadmen (2009) | a footbridge on ropes over the gorge, one end 14 m higher |
| `felsenauviadukt` | Felsenauviadukt, Bern (1974) | the motorway in one box 26 m wide, deep over its three double piers |
| `spreuerbruecke` | Spreuerbrücke, Luzern (1566) | the covered bridge of wood with its bend, the red chapel on a pier |
| `pont-du-mont-blanc` | Pont du Mont-Blanc, Genève (1862, 1965) | the wide road on twelve low spans, flags that lean out over the water at every pier |
| `viaduc-de-chillon` | Viaduc de Chillon, Veytaux (1969) | the motorway above the castle: two haunched boxes, 2 km long, on 22 pairs of walls each |
| `lorraineviadukt` | Lorraineviadukt, Bern (1941) | the four tracks into the station, one arch of 150 m over the Aare |
| `hardturmviadukt` | Hardturmviadukt, Zürich (1969) | 1.1 km of railway on a low box over streets, the river and a second line that joins |
| `grand-pont` | Grand-Pont, Lausanne (1844) | the row of stone arches in the middle of the town, flags over every pier |
| `dreirosenbruecke` | Dreirosenbrücke, Basel (2004) | two decks, trams above, the motorway between trusses below, glass towards the city |
| `schwarzwaldbruecke` | Schwarzwaldbrücke, Basel (1973) | ten lanes on four girders side by side, two rows of four piers |
| `intschireussbruecke` | Intschireussbrücke, Gurtnellen (Gotthard) | two beams of concrete on two tall piers, 77 m over the Reuss |
| `holzbruecke-saeckingen` | Holzbrücke Bad Säckingen, Stein (1700) | Europe’s longest covered bridge of wood, in a flat S over the Rhine; its roof has a step, two chapels and a bay stand beside it on the piers |

★ great budget. Within each group the first are the most important.

## State

| id | Scan to model, median / 95 % | Outline, median | Triangles | Size | Sources, licences | Open |
|---|---|---|---|---|---|---|
| `bundeshaus` | 0.08 / 0.31 m (scan of 2023) | 0.20 m | 38,550 / 5,936 / 624 | 142 kB | swisstopo; photos in `views/bundeshaus.json` | passed |
| `bundeshaus-west` | 0.06 / 0.27 m (scan of 2023) | 0.20 m | 20,933 / 2,433 / 284 | 43 kB | swisstopo; photos in `views/bundeshaus-west.json` | passed |
| `bundeshaus-ost` | 0.13 / 0.40 m (scan of 2023) | 0.20 m | 19,733 / 2,337 / 220 | 41 kB | swisstopo; photos in `views/bundeshaus-ost.json` | passed |
| `eth` | 0.06 / 0.34 m (scan of 2024) | 0.22 m | 41,460 / 6,126 / 615 | 133 kB | swisstopo; photos in `views/eth.json` (east: public domain; south: Georg Mörsch, CC BY-SA 4.0), to look at only | passed; the terrace in front (Polyterrasse, Mensa) stays the surveyed building |
| `kapellbruecke` | 0.03 / 0.14 m (scan of 2020) | 0.10 m | 7,788 / 2,983 / 488 | 34 kB | swisstopo; photo in `views/kapellbruecke.json`, others named in the model | passed; the tower's basket is closed on top (+0.46 m); flower boxes left out; downstream side and the trestles south of the tower only read by eye |
| `kkl` | 0.03 / 0.20 m (scan of 2020) | 0.10 m | 2,685 / 1,274 / 300 | 12 kB | swisstopo; photo in `views/kkl.json`, others named in the model | passed; its glass sides are plain walls without storeys, depth of the lake front from photos; banners, café pergola and basins left out |
| `hofkirche` | 0.07 / 0.19 m (scan of 2020) | 0.22 m | 12,510 / 2,652 / 400 | 54 kB | swisstopo; photos in `views/hofkirche.json`, others named in the model | passed; northern side repeats the southern one, depth of the porch (5.6 m) assumed; garlands and coats of arms simplified, the arcades round the churchyard stay as surveyed |
| `jesuitenkirche` | 0.08 / 0.32 m (scan of 2020) | 0.22 m | 16,237 / 2,689 / 521 | 60 kB | swisstopo; photos in `views/jesuitenkirche.json`, others named in the model | passed; western side mirrors the eastern one, the choir's windows from the south and the lower side windows behind trees assumed; scrollwork and coats of arms simplified |
| `bellinzona-castelgrande` | 0.06 / 0.33 m (scan of 2020) | 0.00 m | 5,978 / 2,250 / 516 | 30 kB | swisstopo; photos in `views/bellinzona-castelgrande.json`, others named in the model | passed; outer ring with the Murata stays as surveyed; northern side of the eastern house, the middle of the southern wing's court side and the western wing's windows behind the tree assumed; sculptures, sunshades and down-pipes left out |
| `bellinzona-montebello` | 0.12 / 0.56 m (scan of 2020) | 0.14 m | 20,327 / 3,002 / 500 | 56 kB | swisstopo; photos in `views/bellinzona-montebello.json`, others named in the model | passed; with the town walls down both sides; iron spikes on three roofs and a shrub on a tower left out of the measuring; corbels on the northern side of the outer ring assumed, some windows of the court read by proportion; steel stairs and railings of today left out |
| `bellinzona-sasso-corbaro` | 0.08 / 0.40 m (scan of 2020) | 0.00 m | 5,586 / 1,475 / 380 | 24 kB | swisstopo; photos in `views/bellinzona-sasso-corbaro.json`, others named in the model | passed; every merlon where the scan has it on castle and tower, those on the north-eastern side of the ward partly by rhythm; the court side of the southern wing was in no photo and has no windows; pergola, stairs and gutters left out |
| `andreasturm` | 0.04 / 0.36 m (scan of 2024, without the mirror images in its panes) | 0.10 m | 3,445 / 1,597 / 352 | 12 kB | swisstopo; plans of the architects (gigon-guyer.ch) and photos in `views/andreasturm.json`, only looked at | passed; the ground floor, which no scan sees, is from plans and one photo |
| `fraumuenster` | 0.08 / 0.31 m (scan of 2024) | 0.22 m | 14,756 / 1,778 / 316 | 58 kB | swisstopo; photo in `views/fraumuenster.json`, others named in the model | passed; the south windows of the nave repeat the northern ones, the wall behind the cloister and the places of the dormers assumed; the cloister stays as surveyed |
| `grossmuenster` | 0.06 / 0.24 m (scan of 2024) | 0.10 m | 20,710 / 2,778 / 468 | 68 kB | swisstopo; photo in `views/grossmuenster.json`, others named in the model | passed; the choir's northern clerestory and the eastern end of the north aisle not seen in any photo; the parapets' whirls as plain round recesses |
| `prime-tower` | 0.05 / 0.63 m (scan of 2024, without the cleaning crane and the mirror images in the glass) | 0.22 m | 2,343 / 915 / 193 | 7 kB | swisstopo; photo in `views/prime-tower.json`, others named in the model | passed; the heights of the overhangs' undersides, the foot of the wedge and the doors from photos, to about 0.5 m |
| `st-peter-zuerich` | 0.04 / 0.23 m (scan of 2024) | 0.10 m | 10,638 / 1,692 / 492 | 40 kB | swisstopo; photo in `views/st-peter-zuerich.json`, others named in the model | passed; west wall blank and the foot of the tower to the east not seen in any photo, southern windows assumed like the northern ones |
| `landesmuseum` ★ | 0.09 / 0.43 m (scan of 2024) | 0.10 m | 26,113 / 4,553 / 589 | 105 kB | swisstopo; photos in `views/landesmuseum.json`, others named in the model | passed; the north sides of the north-west wing and the pavilion, the outer windows of the west range north of the tower and the school's north-east front assumed; undersides of the new wing to 1–2 m; friezes, mosaics and the roof's pattern left out |
| `zuerich-hb` ★ | 0.05 / 0.36 m (scan of 2024) | 0.20 m | 38,354 / 6,070 / 589 | 100 kB | swisstopo; photos in `views/zuerich-hb.json`, others named in the model | passed; west wall of the hall over the cross hall, west side of the south wing, undersides and columns of the shed, doors of the portico and heights of the flagpoles not verified |
| `opernhaus` | 0.07 / 0.41 m (scan of 2024) | 0.22 m | 20,790 / 3,145 / 395 | 69 kB | swisstopo; photos in `views/opernhaus.json`, others named in the model | passed; the back only from a photo of 1891, the west side assumed like the east; reliefs, busts, inscriptions and the forecourt's stairs left out |
| `berner-muenster` | 0.09 / 0.47 m (scan of 2023, without the scaffolds on it) | 0.10 m | 19,743 / 3,051 / 518 | 85 kB | swisstopo; photos in `views/berner-muenster.json` | passed; the north aisle is the picture of the south one, two of its bays stood under a scaffold; tracery and balustrades simplified |
| `chillon` | 0.06 / 0.45 m (scan of 2024) | 0.20 m | 15,499 / 3,030 / 506 | 86 kB | swisstopo; photos in `views/chillon.json`, others named in the model | passed; the court side of the northern wings is in no photo, and the outer wall between the northern and the middle tower stands behind trees; spikes and the flagpole on the roofs are from photos |

| `berner-muenster` | 0.09 / 0.47 m (scan of 2023, without the scaffolds on it) | 0.10 m | 19,764 / 3,048 / 518 | 85 kB | swisstopo; photos in `views/berner-muenster.json` | passed; the north aisle is the picture of the south one, two of its bays stood under a scaffold; tracery and balustrades simplified |
| `zytglogge` | 0.06 / 0.20 m (scan of 2023) | 0.10 m | 4,639 / 965 / 349 | 23 kB | swisstopo; photo in `views/zytglogge.json` | passed; south side not seen in any photo |
| `kaefigturm` | 0.08 / 0.50 m (scan of 2023) | 0.10 m | 5,602 / 743 / 366 | 26 kB | swisstopo; photos in `views/kaefigturm.json` | passed; south side over the house and the yard side of the house not seen in any photo |
| `heiliggeistkirche` | 0.05 / 0.29 m (scan of 2023) | 0.10 m to the scan (`outline`; 0.40 m to the survey) | 19,893 / 2,925 / 507 | 71 kB | swisstopo; photos in `views/heiliggeistkirche.json` | passed; behind the upper gables a narrow gap under the cornice, seen only from above |
| `kirchenfeldbruecke` | 0.05 / 0.15 m (scan of 2023, without the tram on it) | not surveyed as a building | 20,340 / 3,115 / 498 | 52 kB | swisstopo; photos in `views/kirchenfeldbruecke.json`, others named in the model | passed; the road is 8.7 m wide, as the guards leave it, and runs with both tracks on the survey's lines from end to end; lattice, columns and bracing are read from photos and set on the measured ribs; safety nets and the tram's wire left out |
| `polybahn` | 0.05 / 0.24 m (scan of 2024) | not surveyed as a building | 3,785 / 1,594 / 392 | 16 kB | swisstopo; photos named in the model | passed; the rails lie on the line on which the cars go, which is measured at their tops; lower chords, underside, trestles' crosses and the portal are from photos; the northern columns of the trestles, which the scan does not see, stand opposite the southern ones; rope, rollers and wires left out |
| `schloss-thun` | 0.06 / 0.30 m (scan of 2023) | 0.22 m | 5,149 / 1,983 / 498 | 30 kB | swisstopo; photos in `views/schloss-thun.json` | passed; the vanes over the poles are from photos of 2014, the scan did not catch them |
| `jungfraujoch` | 0.06 / 0.67 m (scan of 2022) | 0.10 m against the scan, 0.67 m against the survey | 6,038 / 1,132 / 434 | 26 kB | swisstopo; photos in `views/jungfraujoch.json` | passed; the surveyed building is too small, so the outline is measured against the scan; the ropes over the terrace are left out, what stands under the terraces is not seen in any photo |
| `schilthorn` | none | none | none | none | swisstopo (scan of 2022, survey of 2021, both before the rebuilding) | left out on 23 December 2026: station and lower half were rebuilt until 2026. Rendering, engineer's model and a photo of the building site were solved against the round roof and the west terrace, which still stand: they agree on the station's height to 0.4 m, but its front comes out 2 to 3 m apart. The app shows swisstopo's own building, which is the old state. Look again in autumn 2027, or when swisstopo has flown it again |
| `oberhofen` | 0.07 / 0.41 m (scan of 2022, without the scaffold on the north-east tower) | 0.28 m | 7,212 / 2,360 / 492 | 44 kB | swisstopo; photos in `views/oberhofen.json` | passed; the north side of the north-east tower is from photos, it stood in a scaffold; the lake wing's south front below its dormer and the north-east terrace are in no photo |

| `lausanne` | 0.12 / 0.42 m (scan of 2025) | 0.20 m | 13,924 / 2,610 / 524 | 42 kB | swisstopo; photo in `views/lausanne.json` | passed; the ground floor towards the tracks is assumed; the roof of platform 1 is not in here |
| `luzern` | 0.07 / 0.36 m (scan of 2020) | 0.22 m | 13,482 / 3,142 / 516 | 44 kB | swisstopo; photo in `views/luzern.json` | passed; the walls of the inner yard behind the west corner are assumed; the opening of the front hall into the ground is left out |
| `st-gallen` | 0.10 / 0.49 m (scan of 2024) | 0.10 m | 18,631 / 3,139 / 507 | 59 kB | swisstopo; photos named in the model | passed; the lower storeys of the wing towards the square, the side towards the tracks and the space under the glass hall are assumed |
| `visp` | none | none | none | none | swisstopo; photos on Wikimedia Commons | left out on 23 December 2026: a plain long box that is glass all over, so one calm wall in the drawn map; swisstopo's own building shows the same |
| `bellinzona` | 0.05 / 0.17 m (scan of 2020) | 0.22 m | 9,985 / 1,277 / 318 | 28 kB | swisstopo; photos named in the model | passed; the southern wing's side towards the tracks and the posts of the platform roof are assumed |
| `bern` | 0.05 / 0.42 m (scan of 2023) | 0.28 m | 7,863 / 1,646 / 448 | 24 kB | swisstopo; photo in `views/bern.json` | passed |
| `arth-goldau` | 0.06 / 0.17 m (scan of 2024) | 0.00 m | 6,898 / 1,934 / 446 | 31 kB | swisstopo; photos named in the model | passed; sides of the wings above the ground floor and the back over the terrace assumed |
| `geneve-cornavin` | 0.05 / 0.45 m (scan of 2025) | 0.20 m | 7,543 / 1,252 / 467 | 22 kB | swisstopo; photo in `views/geneve-cornavin.json` | passed; side towards the tracks and the ground floor there assumed; the long canopy, the yard roofs and the link to the platform roof are not in the survey |
| `zuerich-stadelhofen` | 0.05 / 0.31 m (scan of 2024) | 0.14 m | 19,425 / 3,032 / 509 | 71 kB | swisstopo; photos named in the model | passed; the undersides beyond the photos assumed; the stretch of the glass roof under building work in 2024 drawn like the rest |
| `neuchatel` | 0.07 / 0.51 m (scan of 2025) | 0.20 m | 5,972 / 1,140 / 278 | 20 kB | swisstopo; photos named in the model | passed; the walls towards the court and under the platform roof (windows assumed) assumed |

| Bridge | Scan to model, median / 95 % | Deck to the line everything runs on, at most | Supports, all within 0.75 m | Triangles | Size | Open |
|---|---|---|---|---|---|---|
| `langwieser-viadukt` | 0.14 / 0.56 m (scan of 2020) | 2 cm | 11 | 5,433 / 2,476 / 787 | 19 kB | passed; the girders’ width and their cross-beams are from photos |
| `wiesener-viadukt` | 0.12 / 0.52 m (scan of 2020) | 2 cm | 6 | 4,254 / 1,255 / 654 | 18 kB | passed; the ring’s thickness and the heads of the little arches are from photos; single points of overhead wires left out |
| `sunnibergbruecke` | 0.16 / 0.42 m (scan of 2020) | 3 cm | 6 | 5,127 / 2,009 / 708 | 28 kB | passed; the road leans into the bend by up to 9 % in reality and is level across here, as is what runs on it; the cables’ places are measured at the two middle pylons and taken for the others; they are white in reality and grey here, or nobody would see them on the light map |
| `salginatobelbruecke` | 0.05 / 0.19 m (scan of 2020) | 1 cm | 7 | 1,442 / 466 / 296 | 8 kB | passed; the girder’s depth and the cross-walls’ edges are from photos |
| `sitterviadukt` | 0.15 / 0.49 m (scan of 2024) | 2 cm | 9 | 6,237 / 2,400 / 969 | 27 kB | passed; the members’ thickness is read from the scan, to 5 cm |
| `sitterviadukt-sbb` | 0.08 / 0.26 m (scan of 2024) | 2 cm | 6 | 3,809 / 986 / 498 | 12 kB | passed; the walk lies where the scan of 2024 has it, 0.1 – 0.4 m over the survey’s line (1C110C85), which is older |
| `kreisviadukt-brusio` | 0.15 / 0.32 m (scan of 2020) | 1 cm | 8 | 4,672 / 1,636 / 661 | 23 kB | passed; the consoles under the trough are left out; the masts’ brackets are from photos |
| `grandfey-viadukt` | 0.13 / 0.35 m (scan of 2024) | 2 cm | 8 | 8,846 / 3,118 / 601 | 23 kB | passed; the stairs to the walk go up inside the end piers, their steps and doors have usual sizes; the columns’ heads and the walk’s underside are from photos |
| `nydeggbruecke` | 0.13 / 0.37 m (scan of 2023) | 1 cm | 4 | 1,219 / 681 / 438 | 8 kB | passed; the consoles under the cornice and the stairs to the bear park are left out |
| `untertorbruecke` | 0.09 / 0.28 m (scan of 2023) | 1 cm | 2 | 1,107 / 389 / 259 | 6 kB | passed; the noses’ form and the railing are from photos |
| `eglisau-viadukt` | 0.19 / 0.66 m (scan of 2024) | 1 cm | 20 | 7,437 / 3,071 / 1,072 | 25 kB | passed; the twelfth arch on the right bank is buried in the dam and left out |
| `ganterbruecke` | 0.12 / 0.41 m (scan of 2022) | 3 cm | 7 | 4,093 / 1,714 / 755 | 21 kB | passed; the depth of the beam between a pylon’s legs is from photos |
| `kornhausbruecke` | 0.07 / 0.81 m (scan of 2023) | 1 cm | 7 | 9,753 / 3,344 / 1,173 | 43 kB | passed; the crosses in the lattice, the bracing and the posts on the small arches are from photos; the four openings in the piers’ heads are left out; the road lies at its tram tracks’ height, up to 0.16 m under its own line |
| `lorrainebruecke` | 0.10 / 0.38 m (scan of 2023) | 1 cm | 2 | 994 / 518 / 261 | 8 kB | passed; the thickness of the ring that stands out from the walls is an estimate; the brackets under the pavements are left out |
| `soliser-viadukt` | 0.04 / 0.26 m (scan of 2020) | 3 cm | 10 | 3,432 / 1,436 / 906 | 18 kB | passed; the openings on each side of the great arch and the heads of the little arches are from photos; the consoles and the coat of arms are left out |
| `luogelkin-viadukt` | 0.18 / 0.66 m (scan of 2022) | 2 cm | 4 | 3,942 / 1,450 / 579 | 18 kB | passed; the iron profiles at the arches’ feet are left out |
| `zaehringerbruecke` | 0.10 / 0.54 m (scan of 2024) | 3 cm | 6 | 2,859 / 1,265 / 537 | 11 kB | passed; pier 6 stood in a scaffold and is drawn as the others are; safety nets and trolley wires are left out |
| `poyabruecke` | 0.07 / 0.63 m (scan of 2024) | 4 cm | 12 | 7,803 / 3,266 / 1,074 | 35 kB | passed; the piers’ heads are from photos; the distance of the struts under the roof is a usual one |
| `kander-viadukt` | 0.11 / 0.27 m (scan of 2022) | 2 cm | 20 | 6,822 / 2,613 / 1,085 | 20 kB | passed; the old piers’ thickness and the arches’ crowns are from photos; the new girder’s depth in the middle of a span is a usual one |
| `chaerstelenbach-viadukt` | 0.09 / 0.27 m (scan of 2020) | 2 cm | 4 | 3,382 / 1,292 / 537 | 17 kB | passed; the girders’ form is from photos; the arches’ places are those of the railway’s own drawing, set to the measured piers |
| `mittlere-bruecke` | 0.21 / 0.40 m (scan of 2023) | 2 cm | 5 | 3,257 / 1,776 / 605 | 21 kB | passed; the arches’ springing and the chapel’s niche are from photos; the road lies on the survey’s line, which is up to 0.36 m under the scan, and the tram’s tracks lie in it, 5 cm under theirs |
| `jonction-viaduc` | 0.12 / 0.32 m (scan of 2025) | 2 cm | 4 | 5,771 / 1,823 / 968 | 20 kB | passed; no published measures were found; the openings’ tops, the southern arch in the slope and the deck’s thickness are from photos |
| `bietschtalbruecke` | 0.12 / 0.37 m (scan of 2021) | 2 cm | 4 | 7,418 / 3,925 / 1,226 | 44 kB | passed; the members’ thickness and the bracing between the walls are from photos; the stairs below the forecourt keep to the scan, not to the survey’s line (8316CE16) |
| `baltschieder-viadukt` | 0.11 / 0.30 m (scan of 2022) | 2 cm | 6 | 2,742 / 1,365 / 699 | 16 kB | passed; the arches’ crowns, the girder’s depth, its post and struts are from a photo, to some 0.3 m; the second track’s girder beside the arches is an estimate |
| `reichenau-hinterrhein` | 0.07 / 0.81 m (scan of 2020) | 1 cm | 5 | 5,726 / 2,875 / 989 | 23 kB | passed; how far the V reach and how deep the trough is are from photos; the third V is an estimate; the gangway keeps 6.3 m under the rails, as in the scan; its line in `bridges.bin` (72F6C197) is measured there |
| `taminabruecke` | 0.12 / 0.36 m (scan of 2024) | 2 cm | 4 | 4,870 / 1,592 / 964 | 22 kB | passed; how the deck’s depth goes from the legs to its middle is taken from a published drawing |
| `rheinfallbruecke` | 0.10 / 0.24 m (scan of 2024) | 1 cm | 10 | 3,709 / 1,350 / 749 | 13 kB | passed; the arches’ crowns are from a photo, to some 0.2 m; the plinths’ southern side is rounded by the same photo |
| `muensterbruecke` | 0.18 / 0.29 m (scan of 2024) | 1 cm | 3 | 4,218 / 1,500 / 541 | 14 kB | passed; the lanterns’ form and the noses’ step are from photos; the small fifth arch behind the survey’s end is left out |
| `pont-chauderon` | 0.14 / 0.33 m (scan of 2025) | 2 cm | 5 | 10,081 / 2,501 / 946 | 24 kB | passed; the openings over the arches, the rings’ width and the pylons’ form are from photos; the car park and the depot under the arches are left out |
| `wettsteinbruecke` | 0.09 / 0.30 m (scan of 2023) | 1 cm | 3 | 7,950 / 3,364 / 1,208 | 25 kB | passed; ribs and columns are from a photo, to some 0.3 m; the third arch is taken to be like the others; the road lies at its tram tracks’ height, up to 0.12 m over its own line |
| `pont-bessieres` | 0.13 / 0.62 m (scan of 2025) | 2 cm | 3 | 4,611 / 2,031 / 993 | 23 kB | passed; the ribs are from a photo, to some 0.2 m; the number of the ribs, the metro’s trough and its pier are from photos |
| `quaibruecke` | 0.04 / 0.15 m (scan of 2024) | 2 cm | 4 | 11,080 / 1,672 / 792 | 26 kB | passed; the girders’ lower edge and the plinths’ height are from photos, to some 0.3 m; how many girders there are and how far they stand back is an estimate; the bastions on both banks are the land’s |
| `teufelsbruecke` | 0.07 / 0.24 m (scan of 2019) | 2 cm | 4 | 2,573 / 849 / 318 | 13 kB | passed; the old road’s passage has its arch from photos, as the window beside the tunnel and the ledge under the old bridge; the footpath’s passage behind it is in the scan with both its mouths (photos of 2016 do not have it yet), its inside follows the survey’s path `AB339B15`, which the app draws, and the height of its eastern mouth is a usual one; the two small arches and the wall by which the footpath goes on lie behind the survey’s end and are left out |
| `gotteronbruecke` | 0.08 / 0.31 m (scan of 2024) | 2 cm | 3 | 3,389 / 1,339 / 666 | 17 kB | passed; the columns’ places, the ribs’ depth and the beams between them are from photos; the last two pairs of columns on the northern slope are an estimate |
| `charles-kuonen-bruecke` | 0.06 / 0.24 m (scan of 2021) | 3 cm | 2 | 3,692 / 523 / 104 | 8 kB | passed; the ropes, the handrails and how the walkway hangs are measured, and its line in `bridges.bin` (62B29EBC) with them; posts and gratings are from photos; the net and the wind ropes are left out |
| `triftbruecke` | 0.04 / 0.20 m (scan of 2023) | 3 cm | 2 | 3,308 / 796 / 112 | 9 kB | passed; its line in `bridges.bin` (ED6A4412) is measured, too; the scan shows nothing over the walkway: handrails and posts are from photos; the net and the wind ropes are left out |
| `felsenauviadukt` | 0.15 / 0.66 m (scan of 2023) | 1 cm | 19 | 8,706 / 2,846 / 1,031 | 35 kB | passed; the box’s width and depth and the piers’ width are from the published figures and photos; the piers’ thickness and those under the first 87 m are usual ones; the glass on the parapets is measured |
| `spreuerbruecke` | 0.04 / 0.16 m (scan of 2020) | 3 cm | 6 | 2,711 / 950 / 463 | 17 kB | passed; posts, boards, the timber arch and two of the piers (to some 0.7 m) are from photos; the willow and the weirs are left out |
| `pont-du-mont-blanc` | 0.19 / 0.32 m (scan of 2025) | 1 cm | 11 | 6,856 / 2,519 / 789 | 20 kB | passed; the survey has the deck 17 cm higher than the scan, and so has the model; the girders’ haunches and the plinths are from photos, how many girders there are is an estimate |
| `viaduc-de-chillon` | 0.03 / 0.26 m (scan of 2025) | 4 cm | 88 | 11,320 / 3,918 / 1,255 | 48 kB | passed; the pairs of walls the forest hides (three below, five above) stand after the published spans, a few metres either way; the underside’s curve and the cut-out webs are from photos; signs and gantries are left out |
| `lorraineviadukt` | 0.07 / 0.67 m (scan of 2023) | 4 cm | 46 | 12,364 / 3,754 / 1,203 | 45 kB | passed; the beams’ haunches are from photos, their depth and the supports of the slab are usual ones; the trains in the scan are left out |
| `hardturmviadukt` | 0.10 / 0.50 m (scan of 2024) | 4 cm | 39 | 12,015 / 4,186 / 1,238 | 49 kB | passed; the piers are the cadastral survey’s; that they stand in pairs under the edges and grow narrower is from photos; the beam between the two columns beside the box is an estimate; the bridge and roofs of the station Hardbrücke are left out |
| `grand-pont` | 0.05 / 0.26 m (scan of 2025) | 1 cm | 9 | 3,330 / 1,182 / 676 | 12 kB | passed; how far the arches’ crowns lie under the road and the bands on the piers are from photos; that the stone lies in the middle under the deck is a usual one |
| `dreirosenbruecke` | 0.05 / 0.23 m (scan of 2023) | 4 cm | 2 | 12,255 / 3,992 / 992 | 44 kB | passed; the piers are the cadastral survey’s and fit the published spans; the trusses are from photos; how far one sees into the motorway’s tunnel in Grossbasel is as far as the survey’s bridge goes |
| `schwarzwaldbruecke` | 0.06 / 0.88 m (scan of 2023) | 4 cm | 19 | 12,174 / 3,914 / 1,102 | 54 kB | passed; the piers and columns are the cadastral survey’s; the girders’ depth is from a photo; the slabs’ thickness is a usual one; two lanes and two ways cross over with a step the deck does not have (`OFF_LINE`) |
| `intschireussbruecke` | 0.20 / 0.40 m (scan of 2020) | 3 cm | 2 | 1,713 / 523 / 200 | 8 kB | passed; how wide each beam is and the gap between them are an estimate; the slab over the beams and the railings are from photos |
| `holzbruecke-saeckingen` | 0.04 / 0.18 m (scan of 2026) | 1 cm | 6 | 3,723 / 2,441 / 1,022 | 29 kB | passed; which part of the walls is open is from photos, to some 1.5 m along; the flowers, the painted signs and the struts under the deck are left out; its surveyed roof (`62E48E33`) is replaced with it |

The spans and heights published for each bridge, their sources and the photos looked at are named at the top of its script in `models/`.

### What is published, what is from photos, what is an estimate

For the bridges of the last two groups. What is in neither of the last two columns is published or measured: by the laser scan or the cadastral survey (the piers of Felsenau, Lorraineviadukt, Hardturm, Dreirosen and Schwarzwald). "Usual" is what such bridges mostly have.

| Id | Published figures from | From photos | Estimate |
| --- | --- | --- | --- |
| `teufelsbruecke` | [Schöllenen](https://de.wikipedia.org/wiki/Schöllenen) | the ring of cut stone, the old road’s passage with its arch and height, the window beside the tunnel, the ledge under the second bridge’s pier | – |
| `gotteronbruecke` | [Pont du Gottéron](https://fr.wikipedia.org/wiki/Pont_du_Gottéron) | the columns’ places (pairs 13.2 m apart, set to the measured lamps), how deep the ribs are, the girders’ lower edge | the last two pairs of columns on the northern slope |
| `charles-kuonen-bruecke` | [Charles Kuonen Hängebrücke](https://de.wikipedia.org/wiki/Charles_Kuonen_Hängebrücke) | the posts, the beams along the gratings, the blocks at the ends | – |
| `triftbruecke` | [Triftbrücke](https://de.wikipedia.org/wiki/Triftbrücke) | the planks, the handrails and their posts: the scan has nothing over the walkway | – |
| `felsenauviadukt` | [Felsenauviadukt](https://de.wikipedia.org/wiki/Felsenauviadukt) | that the box is as wide as the piers, the curve of its underside, the glass over the parapets | the slope behind a wall on which the road lies before the viaduct (usual) |
| `spreuerbruecke` | [Spreuerbrücke](https://de.wikipedia.org/wiki/Spreuerbrücke) | the posts and boards, the timber arch, the struts, the piers’ width, the places of the two piers the scan does not see (some 0.7 m either way) | – |
| `pont-du-mont-blanc` | [Pont du Mont-Blanc](https://fr.wikipedia.org/wiki/Pont_du_Mont-Blanc) | the girders’ haunches, the piers’ plinths, which side the flags hang to | how many girders there are |
| `viaduc-de-chillon` | [structurae](https://structurae.net/en/structures/chillon-viaduct), [Viaduc de Chillon](https://fr.wikipedia.org/wiki/Viaduc_de_Chillon) | that the box is as wide as the walls, the curve of its underside, the V cut into the webs | the places of eight of the 44 pairs of walls, which the forest hides: after the published spans, a few metres either way |
| `lorraineviadukt` | [Lorraineviadukt](https://de.wikipedia.org/wiki/Lorraineviadukt), structurae 20017323 | the four beams under the deck, their haunches, the beams between them | how deep the beams are (3.5 m), where the slab’s supports stand and how thick they are (usual) |
| `hardturmviadukt` | [Hardturmviadukt](https://de.wikipedia.org/wiki/Hardturmviadukt) | that the columns stand in pairs under the edges, their cut corners, that the broad piers are solid | the beam between the two columns beside the box, the broad piers a tenth narrower at the top, the box 2.2 m deep all along (published: at most 2.21 m) |
| `grand-pont` | [Grand-Pont](https://fr.wikipedia.org/wiki/Grand-Pont_%28Lausanne%29) | how far the arches’ crowns lie under the road (1.45 m), the bands and strips on the piers | that the stone lies in the middle under the deck (usual) |
| `dreirosenbruecke` | [Dreirosenbrücke](https://de.wikipedia.org/wiki/Dreirosenbrücke) | the trusses: a V every 7 m, 11, 15 and 12 of them, which are the published spans | the bearings, how thick the bars are (usual); the wall between the two halves of the motorway’s mouth |
| `schwarzwaldbruecke` | [Schwarzwaldbrücke](https://de.wikipedia.org/wiki/Schwarzwaldbrücke_%28Basel%29) | how deep the girders are and how much narrower the piers are at the water: from one photo, placed by 17 lamps the scan has, too | how thick the carriageways’ slabs are, the girders’ inner faces, that the wall upstream is of glass (usual) |
| `intschireussbruecke` | [Wikimedia Commons](https://commons.wikimedia.org/wiki/Category:Intschireussbrücke), from Röll’s encyclopedia of 1914 | that a slab stands out over the beams, the railings | how wide each beam is and the gap between them |
| `holzbruecke-saeckingen` | [Holzbrücke Bad Säckingen](https://de.wikipedia.org/wiki/Holzbrücke_Bad_Säckingen) | which part of the walls is open and how high (to some 1.5 m along), the boards’ lower edge by the piers, the bays’ timber, the gates | the walls between the town and the third pier on the northern side are like the southern ones |

Measured data: © swisstopo (swissSURFACE3D, swissALTI3D, swissBUILDINGS3D, SWISSIMAGE), open government data, free use with the source named.
