# Line colours

A line is shown in the colour it is known by: Bern's tram 9 is yellow, Zürich's tram 10 pink, a PostAuto yellow. The
same colour is on its badge, on its ride on the map and in the timeline, and on its vehicle among the live vehicles
(the pictogram, and from zoom 15 the vehicle's body).

## Where the colours come from

No official open data set has them: the national GTFS timetable has no `route_color`, ATLAS's line directory has
none, and the HRDF export has them for Lausanne's tl only. So they come from two places, joined by
`tools/build-line-colors.mts` into `src/line-color-data.ts`:

1. **The operators' own material** (`tools/line-colors-official.json`): what each operator or tariff network
   publishes itself. It counts first.
2. **OpenStreetMap**: the `colour` tag of the public transport route relations, which mappers take from the same
   plans. It fills in what the first does not have.

Where both have a line they mostly agree (nine in ten within a shade); where they do not, OpenStreetMap was
usually out of date (Lausanne, the Chablais) or a placeholder (`0000FF`, `red`).

### The operators' own colours

`tools/line-colors-official.json` is a list of networks. Each names its source, how the colour was read there, how
sure the reading is, and the colours by operator (as the timetable names it) and line:

```json
{ "name": "Bern (Libero): the city's lines",
  "source": "https://www.bernmobil.ch/sites/default/files/2025-11/Libero%20Netzplan%20Bern%202026.pdf",
  "how": "labels of the vector network plan: each line number is text on a box in the line's colour",
  "confidence": "high",
  "operators": { "Städtische Verkehrsbetriebe Bern": { "9": "FDC300", "19": "85003F" } } }
```

A value is `RRGGBB`, or `RRGGBB TTTTTT` where the label's text is not white. A network earlier in the list counts
where two have the same line. `from` / `until` (ISO dates) limit a network to the days its colours hold: Luzern's
bus network is renumbered on 13 December 2026, so both editions are in the file and the build takes the one in
force.

Collected on 28 November 2026, from about 55 sources. What counts as one:

- **The network plan** of the operator or its tariff network (Libero, Passepartout, A-Welle, Ostwind, TNW,
  Arcobaleno, …). Most are vector PDFs whose line numbers are text on a box in the line's colour;
  `tools/plan_label_colors.py` reads every label and the colour it stands on (it needs MuPDF's `mutool`; the
  commands are in its header).
- **The operator's website**: its line icons (tpg, tl, TPC), its stylesheet (transN, Auto AG Uri) or the data of its
  own map (Biel).

What does not: search.ch's timetable has a colour for many lines, but for Bern three of thirteen were out of date
against the official plan, and Luzern's too. Wikipedia and memory are no source either. They are good for finding
out where colours exist.

Left out on purpose:

- **A colour that is a class's, not a line's**: Ticino's regional lines are all one grey, BLS draws every RE in
  one blue, ZVV every regional bus in one light blue with a black number (so the buses of the Glattal, the
  Oberland and the Sihltal have no colour of their own, and none here).
- **Readings marked low**: lines two official plans colour differently.
- **PostAuto**, which stays yellow where a regional plan gives its lines the plan's colours.

Kept although they are one colour for many lines, because that is how the operator shows them: Basel's buses
(grey with a black number), TPF's regional lines (its dark red), the night networks (Moonliner's pale yellow,
Luzern's yellow, black with a yellow number in the Aargau and in Chur).

To add or correct a network: find its plan, read it, add an entry with the source, and run the build. The build
checks every entry against the timetable and says what it left out (`--conflicts` lists them): an operator or
line the timetable does not have, a number the operator has for several lines.

### OpenStreetMap

| Source | What it gives |
| --- | --- |
| OpenStreetMap (Overpass), relations `type=route` / `route_master` with `colour` in and around Switzerland | the colour, the line's number (`ref`), its operator (`operator`: mostly the abbreviation, "VBZ", "TPG", "BOS/wimo") |
| ATLAS business organisations (opentransportdata.swiss) | the operators' abbreviations and the number the timetable knows each by |
| The national GTFS timetable, `agency.txt` and `routes.txt` (read by range requests; the archive is 290 MB) | the operators' names as the Kante engine gives them, and the lines each has |

A line gets a colour when relations of its operator carry its number and agree on the colour (three quarters of
them; shades a few steps apart count as one). An operator that paints nearly all its lines the same (85 % of at
least eight) gives that colour to its other lines as well, under `"*"`. Today that is PostAuto's yellow. A few
operators are named in OpenStreetMap by something the register does not list ("Bernmobil" for SVB, "PAZ" for
PostAuto in Zürich): `ALIAS` in the tool.

### What has no colour

- **A number an operator has for several lines.** The app is only told the operator and the number, so it could
  not tell SBB's S1 of Basel from the one of Zürich, or PostAuto's four lines "2". A tram and the bus that replaces
  it are one line. This is why most of SBB's S-Bahn lines have none.
- **Operators across the border** (SNCF's buses, Vorarlberg, southern Baden), which were not looked for.
- **Lines no plan shows**: school and extra runs, replacement buses with a number of their own ("3A").

Of the timetable's bus, tram, S-Bahn and regional train lines, about six in ten have a colour.

```bash
node tools/build-line-colors.mts                  # downloads everything, about a minute; prints what matched
node tools/build-line-colors.mts --osm FILE.json  # with an Overpass answer already on disk
node tools/build-line-colors.mts --conflicts      # also lists what was left out, and why
```

Run it again when the timetable year changes (the operators' names and lines are that year's, and a network's new
edition may begin) and commit the result. The table is part of the app's script: about 25 KB, 9 KB compressed.

## Lines without a colour

`lineColor()` (`src/app/journey-steps.ts`) asks the table by the operator and the line's name ("S7", then "7").
A line it does not have is shown as its kind is in Switzerland:

- long-distance trains (IC, IR, EC, …), the faster regional ones without a colour of their own (RE) and trains
  without a number: the red of the departure boards, with white text. Long-distance lines are never looked up:
  their colours on the network map are not what they are known by.
- everything else: a plain grey, which claims no colour.

## On the page

`src/line-colors.ts` turns a colour into what is drawn (`colorsOf()`):

- **The badge** has the line's colour on both themes, with white text where that can be read (contrast 3 or more),
  else dark text; the line's own text colour where the source has one and it can be read.
- **A line or bar in the colour** (the ride on the map, the timeline, a vehicle's body) is the colour itself where
  it stands out from the background. Where it does not, it is moved: Zürich's white bus lines are drawn dark on the
  light theme, a black line white on the dark one, a dark blue is lifted on the dark map.
- **An outline** goes round a badge whose colour is the page's (white on light, black on dark).

`tools/test_line_colors.mts` checks this for every colour of the table.
