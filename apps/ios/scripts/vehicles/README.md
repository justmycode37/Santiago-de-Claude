# Vehicles

The trains, trams, buses and the rest that the app's map shows, drawn by hand from published data: real lengths, the shape of the front, windows and doors where they are, and the operator's colours.
Python builds one file per type (`Santiago/Resources/Vehicles/<id>.svm`) and two lists: `vehicles.json` (all cars) and `fleet.json` (which run where). How the app draws them: `apps/ios/docs/vehicles.md`.

```
PY=$(apps/ios/scripts/vehicles/setup.sh)
$PY apps/ios/scripts/vehicles/make.py sbb-rabe511 --quick      # builds what has this in its name, and the lists
$PY apps/ios/scripts/vehicles/look.py rabe511-6 --out /tmp/a.png    # draws it with the app's own shaders
$PY apps/ios/scripts/vehicles/look.py rabe511-6 --side --out /tmp/b.png   # only the side, long
$PY apps/ios/scripts/vehicles/look.py others-stoos/car --slope 90 --out /tmp/d.png   # on a track that climbs by 90 in 100
$PY apps/ios/scripts/vehicles/look.py zvb-solo post-solo --row --out /tmp/c.png   # several beside each other
$PY apps/ios/scripts/vehicles/make.py --fleet                  # only the lists, checked against the timetable
```

Both take turns: only one of them runs on a Mac at a time ("waiting for its turn" is no error). What is committed is made without `--quick`, all of it at once on GitHub (about 10 minutes):

```
gh workflow run iOS --ref <branch> -f only=vehicles       # then, with the run's number:
rm apps/ios/Santiago/Resources/Vehicles/*; gh run download <number> -n vehicles -D apps/ios/Santiago/Resources/Vehicles
```

## A vehicle

`models/<family>.py`; what begins with `_` holds shared parts. Look at `models/sbb_regional.py` first.

```python
@vehicle('sbb-rabe511', px=36)          # the id: operator or maker, then the type; px: pixels a metre
def kiss(v):
    c = v.car('end', 25.5, 2.80, 4.595, 0.28)     # name, length, width, height of the roof, height of the lower edge
    c.side.fill('#f1f2f2'); c.side.glazing(0.9, 20, 2.95, 3.72); c.door(6.8, 0.52, 2.55, colour='#e1001a')
    c.front.window(-1, 2.15, 1, 3.35); c.roof.fill('#9aa0a4')
    c.body(PROFILE, nose=Nose(top=…, low=…, wide=…)); c.lamps([(0.98, 1.34)]); c.bogie(3.6); c.gear(9, 13, 1.8, 0.2)
```

- **Metres everywhere.** x from the car's rear (0) to its front (`length`), y to the left, z up from the rail or the road. A cab is at the front; a formation turns the car at the other end (`<`). A funicular's front is the end uphill.
- **Pictures** (`kit/paint.py`): `side`, `front`, `rear`, `roof`; the left side is the right one mirrored unless something is drawn on `left` (buses and one-way trams, which have doors on the right only). Later strokes lie over earlier ones. `side` goes from the lower edge over the round of the roof, so paint it all the way up. `front` and `rear` as one sees them; `window`, `glazing`, `door` mark glass, which the app lights by itself: never paint reflections, shadows or light.
- **`body`**: the right half of the cross-section and a `Nose` (from the side: `top` = the line of front and windscreen, `low` = the lower edge; from above: `wide`), each by metres behind the tip. This is what makes a type recognisable: take it off a side view.
- **Which face takes which picture** goes by where it looks: a windscreen that leans back a lot counts as roof from `roof_from` (0.72 = 46° from upright… raise it to 0.8–0.9 for flat noses, so that the windscreen is painted from `front`), a rounded corner as front from `front_from`.
- **Budget**: at most 3000 / 520 triangles a car (near / middle), a car of 65 m at most, and one page of 1024 × 1024 pixels for a whole type where it can be: lower `px` until it fits (36–40 for trains of 25 m, 44–60 for trams and buses). Similar cars share a model: coaches that differ only in a detail nobody sees from 200 m are one.
- **Roofs count most**: the map looks down on them. Give them their real colour, air conditioning, converters, pantographs, walkways.
- **Bogies**: `c.bogie(x)`. At an end of the car (x = -0.2: the middle of the joint, half of the formation's `gap`) it is one that two cars share: each car draws the half on its own side, so it does not matter which one comes next, or which way round. A car without a cab gets the
  other end's, too, unless you say `both=False`. Give both neighbours the same `base` and `wheel`. `whole=True`: this car alone brings all of it. The lists are only made without an error when at each joint of each formation there is exactly one shared bogie, or none, and no two bogies lie in one another.
- **What stays level** on a slope, like the drums of the Stoosbahn: `with c.level(x, z):` round what is added, the axle's place. Four a car at most, all at one height.
- **Colours**: the paint's own, as in a data sheet or in even light. The app calms them a little. No logos, no lettering, no word marks, no numbers: the bare shapes and stripes of a livery only.
- **Nothing copied**: dimensions and photographs are looked at, never traced into files or used as textures.

## Lines

`fleet/<family>.json`. Formations are listed from the rear to the front:

```json
{"formations": {"rabe511-6": {"cars": ["sbb-rabe511/end<", "sbb-rabe511/mid*4", "sbb-rabe511/end"], "gap": 0.35},
                "post-solo": ["bus-post/solo2"]},
 "operators": {"sbb": ["Schweizerische Bundesbahnen SBB"]},
 "regions": {"zurich": [[47.38, 8.54, 35]]},
 "rules": [{"op": "sbb", "mode": "rail", "cat": "IC", "line": "1 3 8", "use": {"ic2000-10": 3, "rabe502-8": 1}},
           {"op": "sbb", "mode": "rail", "cat": "S", "in": "zurich", "use": "rabe511-6"}]}
```

- `gap`: metres between two cars' bodies (0.6), `cabs`: 1 for what only drives one way (else it is found from the cars).
- `operators`: a short key, and the exact names in the timetable (`operators.json`, made by `gtfs.py`). Several files may name the same operator.
- `rules`: `op`, `mode` (rail tram metro funicular rack cable boat bus), `cat` (IC IR RE S R EC ICE TGV RJX NJ …), `line` (the bare number: "3" for IC3), `in` (a region: circles of latitude, longitude, km); what is left out fits everything. `use`: a formation, a list, or each with how likely it is; a trip always gets the same one. The rule that says the most wins: line, then region, then category, then mode. Two that say the same are an error.
- A rule without `op` is for operators nobody has listed: only the neutral vehicles of `models/neutral.py`, never another operator's colours.

`film.py` makes the few trains the tour's film stands close to, much finer, for that alone (`apps/ios/docs/tour.md`); the app's files are not touched by it.
