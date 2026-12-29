# Line colours

A line is shown in the colour it is known by: Bern's tram 9 is yellow, Zürich's tram 10 pink, a PostAuto yellow. The
same colour is on its badge, on its ride on the map and in the timeline, and on its vehicle among the live vehicles
(the pictogram, and from zoom 15 the vehicle's body).

## Where the colours come from

No official open data set has them: the national GTFS timetable has no `route_color`, ATLAS's line directory has
none, and the HRDF export has them for Lausanne's tl only. So they come from two places, joined by
`tools/build-line-colors.mts` into `shared/lines/operators.mts`:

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

A value is `RRGGBB`, or `RRGGBB TTTTTT` where the label's text is not white. Where the operator has several lines
of one number, the key says which: `"S3 @ Wetzikon ZH"` is its S3 that goes to Wetzikon (any destination only that
line has, as the timetable writes it). A network earlier in the list counts where two have the same line. `from` / `until` (ISO dates) limit a network to the days its colours hold: Luzern's
bus network is renumbered on 13 December 2026, so both editions are in the file and the build takes the one in
force.

Collected on 28 and 30 November 2026, from about 95 sources. `checked` lists the operators that were looked for
and have no colour of their own, with what their material shows instead. What counts as a source:

- **The network plan** of the operator or its tariff network (Libero, Passepartout, A-Welle, Ostwind, TNW,
  Arcobaleno, …). Most are vector PDFs whose line numbers are text on a box in the line's colour;
  `tools/build_platforms.py --plan-colors` reads every label and the colour it stands on (it needs MuPDF's `mutool`; the
  commands are in its header).
- **The operator's website**: its line icons (tpg, tl, TPC), its stylesheet (transN, Auto AG Uri) or the data of its
  own map (Biel).

What does not: search.ch's timetable has a colour for many lines, but for Bern three of thirteen were out of date
against the official plan, and Luzern's too. Wikipedia and memory are no source either. They are good for finding
out where colours exist.

Left out on purpose:

- **A colour that is a class's, not a line's**: Ticino's regional lines are all one grey, Basel's regional buses
  one green, BLS draws every RE and IR in one blue and every R in grey, the ZVV every regional bus as a black
  number on white (so the buses of the Glattal and of the Zürichsee and Oberland have no colour of their own, and
  none here; the Zimmerberg's do, on the SZU's own plan), and every night S-Bahn in black.
- **Readings marked low**: lines two official plans colour differently, trips of one operator on another's line.
- **PostAuto**, which stays yellow where a regional plan gives its lines the plan's colours.

Kept although they are one colour for many lines, because that is how the operator shows them: Basel's buses
(grey with a black number), TPF's regional lines (its dark red), the night networks (Moonliner's pale yellow,
Luzern's yellow, black with a yellow number in the Aargau and in Chur).

To add or correct a network: find its plan, read it, add an entry with the source, and run the build. The build
checks every entry against the timetable and says what it left out (`--conflicts` lists them): an operator or
line the timetable does not have, a number the operator has for several lines without a place that says which
(the message lists where each goes).

### OpenStreetMap

| Source | What it gives |
| --- | --- |
| OpenStreetMap (Geofabrik's extracts of Switzerland, Liechtenstein and the regions around the border), relations `type=route` / `route_master` with `colour` in and around Switzerland | the colour, the line's number (`ref`), its operator (`operator`: mostly the abbreviation, "VBZ", "TPG", "BOS/wimo") |
| ATLAS business organisations (opentransportdata.swiss) | the operators' abbreviations and the number the timetable knows each by |
| The national GTFS timetable: `agency.txt`, `routes.txt`, `trips.txt` and `stops.txt` (read by range requests: 56 MB of the archive's 290) | the operators' names as the Kante engine gives them, the lines each has, and where each line's trips go |

A line gets a colour when relations of its operator carry its number and agree on the colour (three quarters of
them; shades a few steps apart count as one). An operator that paints nearly all its lines the same (85 % of at
least eight) gives that colour to its other lines as well, under `"*"`. Today that is PostAuto's yellow. A few
operators are named in OpenStreetMap by something the register does not list ("Bernmobil" for SVB, "PAZ" for
PostAuto in Zürich): `ALIAS` in the tool.

### Several lines under one number

The app is only told a line's operator and number, and an operator may run several lines under one: SBB has an S3
in Zürich, in Basel and in Luzern, PostAuto a line 2 in four towns. They are told apart by where they go:

- The build takes each line's destinations from the timetable's trips (`trip_headsign`). Routes of one number
  that end within 3 km of each other are one line: a tram and the bus that replaces it, a line the timetable has
  in two parts.
- A relation of OpenStreetMap counts for the line that goes nearest the middle of the relation.
- The table lists each line that has a colour with its destinations
  (`"S3": "3971B8@Olten;Laufen;…|0097D8@Wetzikon ZH;Bülach;…"`), and `lineColor()` picks the one that goes where the
  ride goes: its headsign, which the engine has from the same timetable. A ride to a place that is in none of the
  lists (a rare short working) has no colour.

### What has no colour

- **Lines no plan shows**: school, event and extra runs (Lausanne's 81–84, Neuchâtel's 1–15 of a few nights a
  year), replacement buses with a number of their own (Bern's "3A" to "9B", which BERNMOBIL gives no colour).
- **Replacement services, cable cars, funiculars and boats**, which have no line colours.

Of the timetable's bus, tram, S-Bahn and regional train lines, about seven in ten have a colour. Most of those
without are regional buses whose network draws them all alike (the ZVV's, Ticino's, Basel's) and lines across the
border that no plan of their network shows.

```bash
node tools/build-line-colors.mts                       # downloads what is missing, a few minutes; prints what matched
node tools/build-line-colors.mts --osm FILE.json       # with the relations already read (osm_pbf.py's answer to its query)
node tools/build-line-colors.mts --pbf FILE            # with this extract of Switzerland (see below)
node tools/build-line-colors.mts --timetable FILE.zip  # with a timetable archive already on disk
node tools/build-line-colors.mts --conflicts           # also lists what was left out, and why
```

Run it again when the timetable year changes (the operators' names and lines are that year's, and a network's new
edition may begin) and commit the result. The table is part of the app's script: about 40 KB, 15 KB compressed.

### The Geofabrik extracts

The relations are read from Geofabrik's extracts by `tools/osm_pbf.py --around`: Switzerland, Liechtenstein and the
whole regions around the border (the list of `engine/scripts/fetch-data.sh`; not the engine's own copies, which are cut
to the land round its stops and keep no route whole). They are downloaded once to `~/.cache/osm-extracts/` (about
5 GB, again when a month old) and read in about two minutes. No server, no rate limit, the same answer every time.

Before December 2026 the build asked Overpass. Compared on the extracts' date (8 December 2026, Overpass asked for that
moment with `[date:…]`): the same 11,318 relations with the same tags, the same centre for all but 30 (trains to
Berlin or Hamburg and long cycle routes, which reach beyond the regions read; they change no line), and
`shared/lines/operators.mts` byte for byte the same, 1,842 lines of 126 operators. The Swiss extract alone gives 8 lines
fewer: Südbadenbus 7302, 7307, 7309 (Rheinfelden to Schopfheim), Sibra 4, 5, 11 (Annecy) and LIECHTENSTEINmobil
N1, N4, networks wholly beyond the border that the timetable lists nevertheless.

## Lines without a colour

`lineColor()` (`apps/web/src/app/journey-steps.ts`) asks the table by the operator and the line's name ("S7", then "7"), and
by where the ride goes where the operator has several lines of that name.
A line it does not have is shown as its kind is in Switzerland:

- long-distance trains (IC, IR, EC, …), the faster regional ones without a colour of their own (RE) and trains
  without a number: the red of the departure boards, with white text. Long-distance lines are never looked up:
  their colours on the network map are not what they are known by.
- everything else: a plain grey, which claims no colour.

## From the timetable to the screen

`shared/lines/categories.mts` defines the transport categories and how their numbers are written.
`shared/lines/palette.mts` chooses the text, strokes and edges for a line. The web uses it directly.
Run `npm run shared` after changing these rules or rebuilding the operator table. It writes the native
category sets and the iPhone and journey card palettes. The Android asset build compiles its own palette
with the same code. All lookups work offline.

The website and iPhone use these display rules.

- **Badges** keep the line colour on both themes. The label uses the supplied text colour when it meets 4.5:1
  contrast. Otherwise it uses white, dark ink or black to reach that minimum.
- **Journey maps** keep the line colour and give it a light or dark outline for contrast. This keeps even a
  black route legible at night. The timeline, progress bar and vehicles adapt the stroke to the theme.
- **Zürich trams** use the INFO+ tram palette for the current VBZ and Glattal operator names.
  Line 6 uses the orange-gold from the [ZVV city plan](https://www.zvv.ch/content/dam/fahrgastinfo/netzpl%C3%A4ne/stadt-zuerich.pdf).

Android keeps its 3:1 badge text threshold and the timetable operator’s own tram colours.
Journey cards use their own dark background. The iPhone also adjusts outlines at display time for
Increase Contrast, including widgets carrying older colours.

`apps/web/tests/test_live_transit.mts` checks badge contrast across the colour table.
