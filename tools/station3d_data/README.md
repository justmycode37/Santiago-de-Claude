# Open-data layers for the station models

`tools/build_station3d.py` reads these files when it builds `stations3d/<key>.js` (one folder per station key).
A model is built without a layer that is missing; the builder prints which. `--data DIR` points it at another folder.

All files are in the frame of the model (`stations3d/SCHEMA.md`): local metres around the station's origin, x east,
y north. Heights are metres relative to level 0.

| File | What | Used for | Source | Attribution in the model |
| --- | --- | --- | --- | --- |
| `bern/heights.json` | 52 measured heights around Bern station; zero = surface of the SBB platforms, 540.74 m above sea level (LN02) | level table (in the builder's station table) and the spot heights of the streets | swisstopo swissSURFACE3D and swissBUILDINGS3D 3.0; cadastral survey of the City of Bern (fixed points) | `© swisstopo`, `Geodaten Stadt Bern` |
| `bern/shell_mesh.json` | roofs and walls of 9 key structures, 2,541 triangles | `shellMesh` | swisstopo swissBUILDINGS3D 3.0 (LoD2) | `© swisstopo` |
| `bern/shell.geojson` | footprints with base and top of 45 buildings and structures (WGS84) | heights of the neighbouring buildings in `shell` | swisstopo swissBUILDINGS3D 3.0, LiDAR | `© swisstopo` |
| `bern/platform_edges.geojson` | one line per track along the platform kerb, 1 m points (WGS84); track 3 coarse, track 4 only its western 179 m, no 11 and 21–24 | check of the platform outlines, sector spans along curved kerbs, extending platforms that OSM draws short | SBB open data | `data.sbb.ch` |
| `<key>/sectors.json` | sector centres per track: `{ ref, name, xy }` | `sectors` | SBB open data (sector boards, platform edges) | `data.sbb.ch` |
| `<key>/spans.json` | from–to of each sector along the platform edge | `sectorSpans`, heading of the sector signs | SBB open data | `data.sbb.ch` |
| `<key>/boards.json` | the sector boards themselves (position, letters on both faces, how they are mounted) | `props` (`sector-sign`) | SBB open data | `data.sbb.ch` |
| `<key>/av_objects.geojson` | the cadastral survey's individual objects round the station (underground buildings, tunnels and underpasses, canopies, pillars), in the model's local metres | the companion's `av` layer (`tools/station3d_av.py`, read by `tools/station3d_solid.py` too): measured walls below ground, pillars, canopies in first person | Amtliche Vermessung (Einzelobjekte) via geodienste.ch; ZH, BE, BS, GE, ZG, AG: "Freie Nutzung. Quellenangabe ist Pflicht" | `Amtliche Vermessung Kanton Zürich` / `… Kanton Bern` / `… Kanton Basel-Stadt` / `… Kanton Zug` / `… Kanton Aargau`, `Mensuration officielle Canton de Genève` (in the companion's attribution) |
| `<key>/furniture.json` | clocks and ticket machines (no level in the source; `level` is set by hand in the files of `bruennen` and `buempliz-nord`, see below) | `props` (`clock`, `ticket-machine`) | SBB open data | `data.sbb.ch` |
| `<key>/platform_edges.geojson` | one line per track along the platform kerb (WGS84), from SBB's BehiG stop-edge points; `station3d_sbb_layers.py` writes it for a station whose `layers` list it | as Bern's above; names the survey's platforms | SBB open data | `data.sbb.ch` |
| `<key>/platform_outlines.geojson` | the cadastral survey's platforms (Art Bahnsteig, WGS84), each with the tracks of the kerb lines along it (`station3d_av.py <key> --platforms`) | platform outlines where OpenStreetMap has none | Amtliche Vermessung (Einzelobjekte) via geodienste.ch | `Amtliche Vermessung Kanton Zürich` (or the canton's) |

Licences: all three sources are open data that may be used in a public app when the source is named with the
strings in the last column (as recorded in the README of the research folder the files come from). Check the terms
of use of swisstopo, the City of Bern and data.sbb.ch before using the files for anything else.

Where they come from in this project: `heights.json` and `shell_mesh.json` are copies of the files in
`Santiago-de-Claude-research/enrich/` (its README has fields, methods and known problems; built 2026-11-21 by
`scripts/enrich/`). The sector, span, board and furniture files are copies of
`Santiago-de-Claude-research/reuse/<key>.*.json` (built by `reuse/tools/extract_sectors.py` and
`extract_furniture.py` with the origins `7.4391, 46.9488` for `bern` and `7.4655, 46.9672` for `wankdorf`).

`bruennen/furniture.json` (2 clocks, 2 ticket machines) and `buempliz-nord/furniture.json` (4 clocks, 2 ticket
machines) were made on 2026-11-21 with the same `extract_furniture.py` from the station files of
`Santiago-de-Claude-research/bern-transit-3d/bern-research/stations/data/focus/` (origins `7.3752, 46.9440` and
`7.3900, 46.9459`). Neither station has sector boards in the SBB data. Their `level` was then set by hand, because
the rule below picks the wrong floor for two of the ten pieces: at Brünnen Westside all four are on the train
platforms (level 1; both ticket machines are BLS machines and lie within 3.5 m of the two BLS machines OSM has on
platforms 1 and 2, and both clocks lie on the outlines of the train platforms; one machine also lies on the outline
of the tram platform drawn below platform 1), at Bümpliz Nord all six are on the platforms, in the station building
or on the forecourt (level 0; one clock on the building is nearer to the floor of the underpass than to any
level-0 area of the model).

Known problems that matter here:

- Not measurable from these sources, so estimates in the level table: the underpass floor, today's RBS platforms and
  the walking floor of the Welle.
- The deck walls of the mesh reach down to −3.5 m; the builder clips the mesh at −1 m.
- Sector boards without a track number in the SBB data were assigned to the nearest edge (nine, all track 3).
- Furniture has no level in the source: the builder takes `level` from the file when it is set there by hand (a
  level the model does not have leaves the piece out rather than putting it on 0), else puts a piece on the level of
  the train platforms (0 at most stations) when it lies on one of them, else on the level of the nearest walkable area within 15 m, else leaves it out. A level that
  came from SBB's section name (`"level_from": "sbb_section"`, Zürich HB) is only a hint, see below.

## Zürich HB (`zurich/`)

`zurich_szu_edits()` in `tools/build_station3d.py` supplies the rebuilt SZU island and replaces the earlier
platform and access ways in the December 2026 OSM extract. The sources are SZU's approval drawings
[10.1 Perronhalle](https://www.szu.ch/de/api/download-1043/),
[10.2 ShopVille](https://www.szu.ch/de/api/download-1046/) and
[10.3 Möblierung](https://www.szu.ch/de/api/download-1044/). Coordinates use PDF points from the top left of
sheet 10.1 at 1:200. The two west lifts and the straight track section anchor the drawing to the station.
Track 21 extends past Limmat. Track 22 ends earlier. The walking surface excludes the service rooms and
the structures under the Sihl and Mitte stairs.

The platform is level −3, between the passages and Museumstrasse. The model uses one elevation
(about 396.4 m, 55 cm above the rail heads) along the island. Position, flight widths and which side of
each escalator pair runs up are approximate. The [SZU project description](https://www.szu.ch/de/unsere-zukunftsformel/bahnhof-hb-szu/)
gives the escalator directions at each access. The [opening notice](https://www.szu.ch/de/api/download-2162/)
keeps only the fixed Sihl stairs closed through 22 December 2026. Both escalators there are available.

`boards.json`, `sectors.json` and `furniture.json` are made by `tools/station3d_sbb_layers.py zurich` straight from
data.sbb.ch (`sektortafel`, `haltestelle-uhr`, `billetautomat`), for the stop ids and extent in `STATIONS`:

- The sector signs of tracks 3-18 carry their own sector's letter on both faces ("A|A"), about two per sector; the
  sector centre is their middle. (At stations whose signs mark the border between two sectors, "B|C", the script puts
  a centre midway between the two borders; checked on Wankdorf against the centres there: median 3 m, at most 7 m.)
- data.sbb.ch has no sector signs for Löwenstrasse (31-34) and Museumstrasse (41-44), and no platform-edge lines any
  more (`perronkante` was withdrawn), so Zürich has no `spans.json` and no `platform_edges.geojson`.
- Clocks and ticket machines are all those inside the model's extent. Where SBB files one under the section
  "Zurich HB Lowenstrasse" or "Zurich HB Museumstrasse" (`sbb_sections` in `STATIONS`), the script writes −5 or −4
  with `"level_from": "sbb_section"`. These sections are operating areas, not floors: SBB files many street-level
  clocks under them, among them clocks hung from the hall roofs (`BA-Dach_BE Langshalle`, `Alte Haupthalle`) and from
  catenary masts (`FS-Mast`). So the builder keeps a section's level only for a piece within 15 m of a walkable area
  on that floor and not hung from a roof or mast (`BA-Dach…`, `FS-…`: it goes on the highest floor walkable within
  15 m). The rest are placed like any other furniture. With the 2026-11-21 data the model has 8 clocks and 7 ticket
  machines on −5 and 17 clocks and 3 ticket machines on −4; 42 of the section-filed pieces went to street level. The Museumstrasse clocks
  without a mounting (`montage_an` empty) stay on −4: nothing in the data says where they hang, and they lie over
  that floor's platforms.

## Basel SBB (`basel/`) and Luzern (`luzern/`)

`boards.json`, `sectors.json` and `furniture.json` are made by `tools/station3d_sbb_layers.py basel` and
`... luzern` from data.sbb.ch, like Zürich's (2026-11-21):

- **Basel SBB**: 86 sector signs on tracks 1-4, 6-11, 14-16, 18-20 and the French tracks 30-35 (data.sbb.ch has 106 in
  the extent; 20 carry no track number and are left out). Most carry their own sector's letter on both faces
  ("A|A"); on tracks 14-20 there are also signs at the borders ("E|D", "C|B", 27 of them), which the script only uses
  where a sector has no sign of its own. No signs for tracks 5 and 12. 79 sector centres: median 0.0 m from the OSM
  platform of their track (76 on it, at most 6.6 m off). 81 clocks and 19 ticket machines; SBB files them all under
  one section ("Basel SBB"), so the builder gives them their level (one clock lies near no walkable area and is left
  out).
- **Luzern**: 60 sector signs on tracks 2-15, all "A|A" style, 54 of them hanging; 60 sector centres, median 0.5 m
  from their platform (30 on it, at most 5.2 m off; the builder moves the others onto it). 52 clocks (11 of them filed
  under the section "Luzern Cargo") and 14 ticket machines.
- Neither station has platform-edge lines (`perronkante` was withdrawn) or measured heights here: no `spans.json`,
  no `heights.json`. The level heights in the builder's station table come from OSM step counts, ATLAS platform
  heights and swisstopo terrain (see the comments there).

## Lausanne (`lausanne/`) and Genève (`geneve/`)

Made by `tools/station3d_sbb_layers.py lausanne` and `... geneve` (2026-11-21), as for Zürich HB.

- **Signs at the borders.** At both stations the sector signs mark the border between two sectors ("B|A", "G|H"),
  so the script puts each centre midway between the two borders, and an end sector as far beyond its one border
  as its neighbour reaches on the other side. A few signs carry their own letter on both faces ("F|F" and "G|G"
  on track 1 at Lausanne, "A|A" on 70, on 2 and 3 at Genève) or one face only, at the platform ends ("A|-").
  About nine in ten hang from the platform roofs.
- **Lausanne:** 56 signs, 54 sector centres: A-G on tracks 1, 3, 4 and 8, A-H on 5, 6 and 7, A-B on 70. 49 centres
  lie on their OSM platform, the median distance is 0 m. The worst is 7H, 34 m past the west end of the OSM outline
  of platform 7/8 (the builder snaps it to that end). 14 clocks and 15 ticket machines.
- **Genève:** 60 signs, 55 sector centres: A-G on track 1, A-H on 2-7. Track 10 has one sign under "10" and one
  under "010" and no centres. 54 centres lie on their platform, the median distance is 0 m, the worst is 1 m.
  27 clocks and 21 ticket machines.
- **Furniture levels.** SBB lists all the furniture of each station in one section ("Lausanne", "Geneve"), so
  `sbb_sections` cannot place any of it below ground. The builder sets the level. At Genève the train platforms
  are level 2, and the sector signs and the furniture standing on a platform go on that level.
- **Not available.** There is no `spans.json` and no `platform_edges.geojson`: data.sbb.ch no longer offers its
  platform-edge lines.

## Winterthur (`winterthur/`)

Made by `tools/station3d_sbb_layers.py winterthur` (2026-12-09), as for Zürich HB: 65 sector signs and 59 sector
centres on tracks 1-9 (3 moved onto their OSM platform by the builder), 40 clocks and 9 ticket machines. SBB lists
them in one section, none underground: no `sbb_sections`. No `spans.json`, no `platform_edges.geojson`, no measured
heights.

## Zürich Oerlikon (`oerlikon/`)

Made by `tools/station3d_sbb_layers.py oerlikon` (2026-12-09), as for Zürich HB: 39 sector signs and 30 sector centres
on tracks 1-8, 45 clocks and 11 ticket machines, all in one SBB section (no `sbb_sections`). No `spans.json`, no
`platform_edges.geojson`, no measured heights.

## Olten (`olten/`)

Made by `tools/station3d_sbb_layers.py olten` (2026-12-09), as for Zürich HB: 51 sector signs and 35 sector centres on
tracks 1-4 and 7-12, 23 clocks and 7 ticket machines, all in one SBB section. `av_objects.geojson` by
`tools/station3d_av.py olten` (Amtliche Vermessung Kanton Solothurn, 2026-12-13): 41 measured underground walls
(1,004 m), 54 floor fills (295 m²) and 15 canopies.

## Aarau (`aarau/`)

Made by `tools/station3d_sbb_layers.py aarau` (2026-12-09), as for Zürich HB: 27 sector signs and 27 sector centres on
tracks 1-6 (none on the AVA's 11-13), 17 clocks and 7 ticket machines, all in one SBB section. `av_objects.geojson` by
`tools/station3d_av.py aarau` (Amtliche Vermessung Kanton Aargau, 2026-12-13): 49 measured underground walls (381 m),
39 floor fills (160 m²) and 9 canopies.

## Chur (`chur/`)

Made by `tools/station3d_sbb_layers.py chur` (2026-12-09), as for Zürich HB: 53 sector signs and 40 sector centres on
tracks 1, 2, 4, 5 and 7-14, 28 clocks and 5 ticket machines. No cadastral survey (Graubünden is not among the cantons
`tools/station3d_av.py` fetches).

## Zollikofen (`zollikofen/`)

Made by `tools/station3d_sbb_layers.py zollikofen` (2026-12-09): no sector signs (SBB lists none here), 8 clocks and
4 ticket machines. `av_objects.geojson` by `tools/station3d_av.py zollikofen` (Amtliche Vermessung Kanton Bern):
canopies and pillars of the platforms.

## Zürich Stadelhofen (`stadelhofen/`)

Made by `tools/station3d_sbb_layers.py stadelhofen` (2026-12-09), as for Zürich HB: 15 sector signs and 9 sector
centres on tracks 1-3 (4 moved onto their OSM platform by the builder), 10 clocks and 6 ticket machines, all in one
SBB section. `av_objects.geojson` by `tools/station3d_av.py stadelhofen` (Amtliche Vermessung Kanton Zürich): the
underground buildings and tunnels round the station and the platform canopies.

## Zürich Hardbrücke (`hardbruecke/`)

Made by `tools/station3d_sbb_layers.py hardbruecke` (2026-12-09), as for Zürich HB: 28 sector signs and 24 sector
centres on tracks 1-4, 12 clocks and 8 ticket machines. `av_objects.geojson` by `tools/station3d_av.py hardbruecke`
(Amtliche Vermessung Kanton Zürich): the underpasses, the platform canopies and the pillars of the bridge.

## Zürich Enge (`enge/`)

Made by `tools/station3d_sbb_layers.py enge` (2026-12-09), as for Zürich HB: 14 sector signs and 12 sector centres on
tracks 1 and 2, 4 clocks and 1 ticket machine. `av_objects.geojson` by `tools/station3d_av.py enge` (Amtliche
Vermessung Kanton Zürich): the underpasses, the platform canopies and their pillars.

## Zürich Wiedikon (`wiedikon/`)

Made by `tools/station3d_sbb_layers.py wiedikon` (2026-12-09), as for Zürich HB: 21 sector signs and 18 sector
centres on tracks 1-3, 6 clocks and 1 ticket machine. `av_objects.geojson` by `tools/station3d_av.py wiedikon`
(Amtliche Vermessung Kanton Zürich): the underground buildings round the station, the platform canopies and their
pillars.

## Zürich Wipkingen (`wipkingen/`)

Made by `tools/station3d_sbb_layers.py wipkingen` (2026-12-09), as for Zürich HB: 9 sector signs and 6 sector centres
(on track 1 only: SBB lists none for track 2), 4 clocks and 2 ticket machines. `av_objects.geojson` by
`tools/station3d_av.py wipkingen` (Amtliche Vermessung Kanton Zürich): the underground buildings round the station,
the tunnels and the platform canopies.

## Zürich Tiefenbrunnen (`tiefenbrunnen/`)

Made by `tools/station3d_sbb_layers.py tiefenbrunnen` (2026-12-09), as for Zürich HB: 13 sector signs and 13 sector
centres on tracks 1-3, 7 clocks and 1 ticket machine. `av_objects.geojson` by `tools/station3d_av.py tiefenbrunnen`
(Amtliche Vermessung Kanton Zürich): the underground buildings round the station, the underpass and the platform
canopies.

## Stettbach (`stettbach/`)

Made by `tools/station3d_sbb_layers.py stettbach` (2026-12-09), as for Zürich HB: 12 sector signs and 12 sector centres
on tracks 1 and 2, 4 clocks and 2 ticket machines. `av_objects.geojson` by `tools/station3d_av.py stettbach`
(Amtliche Vermessung Kanton Zürich): the underground buildings round the station, the tunnels and the canopies of the
tram and bus stops.

## Zürich Altstetten (`altstetten/`)

Made by `tools/station3d_sbb_layers.py altstetten` (2026-12-10), as for Zürich HB: 34 sector signs and 30 sector
centres on tracks 2, 3, 4, 6 and 7, 8 clocks and 4 ticket machines; and `platform_edges.geojson`, the kerb line of each
of those tracks from SBB's BehiG stop-edge points (`21196_behig-haltekantepunkt`, about 1 m apart; their stationing
is not in order along the edge, so the points are ordered along it; P 55 all along). `platform_outlines.geojson` by
`tools/station3d_av.py altstetten --platforms` (Amtliche Vermessung Kanton Zürich, Einzelobjekte, Art Bahnsteig): the
two island platforms, 2,806 m² (tracks 3 and 4) and 3,133 m² (tracks 6 and 7), which OpenStreetMap has no outline
for; the builder adds them. `av_objects.geojson` by `tools/station3d_av.py altstetten`: the underground buildings
round the station, the underpasses, the platform canopies and pillars.

## Zürich Wollishofen (`wollishofen/`)

Made by `tools/station3d_sbb_layers.py wollishofen` (2026-12-10), as for Zürich HB: 10 sector signs and 10 sector
centres on tracks 3 and 4, 5 clocks and 3 ticket machines. `av_objects.geojson` by `tools/station3d_av.py wollishofen`
(Amtliche Vermessung Kanton Zürich): the underground buildings round the station, the underpass and the platform
canopies.

## Zürich Selnau (`selnau/`)

Made by `tools/station3d_sbb_layers.py selnau` (2026-12-10): data.sbb.ch has no sector signs, clocks or ticket machines for the SZU's station, so the three files are empty. `av_objects.geojson` by `tools/station3d_av.py selnau` (Amtliche Vermessung Kanton Zürich): the underground buildings and tunnels round the station, the canopies and pillars.

## Zürich Affoltern (`affoltern/`)

Made by `tools/station3d_sbb_layers.py affoltern` (2026-12-10), as for Zürich HB: 5 sector signs and 4 sector centres on tracks 1 and 2, 3 clocks and 1 ticket machine. `av_objects.geojson` by `tools/station3d_av.py affoltern` (Amtliche Vermessung Kanton Zürich): the underground buildings round the station, the tunnels, the platform canopies and pillars.

## Zürich Seebach (`seebach/`)

Made by `tools/station3d_sbb_layers.py seebach` (2026-12-10), as for Zürich HB: 4 sector signs and 4 sector centres on tracks 2 and 3, 2 clocks and 1 ticket machine. `av_objects.geojson` by `tools/station3d_av.py seebach` (Amtliche Vermessung Kanton Zürich): the underground buildings round the station, the underpass and the platform canopies.

## Zürich Leimbach (`leimbach/`)

Made by `tools/station3d_sbb_layers.py leimbach` (2026-12-10). SBB publishes no sector signs, clocks or ticket machines for this SZU station, so the three files are empty. `av_objects.geojson` by `tools/station3d_av.py leimbach` (Amtliche Vermessung Kanton Zürich): the underground structures round the station, the underpass and the platform canopies.

## Zürich Saalsporthalle (`saalsporthalle/`)

Made by `tools/station3d_sbb_layers.py saalsporthalle` (2026-12-10). SBB publishes no sector signs, clocks or ticket machines for this SZU station, so the three files are empty. `av_objects.geojson` by `tools/station3d_av.py saalsporthalle` (Amtliche Vermessung Kanton Zürich): the underground structures round the station, the underpass and the platform canopies.

## Zürich Brunau (`brunau/`)

Made by `tools/station3d_sbb_layers.py brunau` (2026-12-10). SBB publishes no sector signs, clocks or ticket machines for this SZU station, so the three files are empty. `av_objects.geojson` by `tools/station3d_av.py brunau` (Amtliche Vermessung Kanton Zürich): the structures round the station, the platform canopies and the pillars of the motorway viaduct.

## Wetzikon (`wetzikon/`)

Made by `tools/station3d_sbb_layers.py wetzikon` (2026-12-10), as for Zürich HB: 22 sector signs and 14 sector centres
on tracks 1-5, 9 clocks and 2 ticket machines, and `platform_edges.geojson` (as at Altstetten; P 55 on all five
tracks). `av_objects.geojson` by `tools/station3d_av.py wetzikon`: the underground buildings, the underpasses and the
platform canopies.

## Uster (`uster/`)

Made by `tools/station3d_sbb_layers.py uster` (2026-12-10), as for Zürich HB: 21 sector signs and 18 sector centres on
tracks 1-3, 15 clocks and 4 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines: the kerbs lie
0.07-0.27 m from them, median). `av_objects.geojson` by `tools/station3d_av.py uster`: the underground buildings, the
underpasses and the platform canopies.

## Dietikon (`dietikon/`)

Made by `tools/station3d_sbb_layers.py dietikon` (2026-12-10), as for Zürich HB: 20 sector signs and 18 sector centres
on tracks 1 and 3-6 (none on the Aargau Verkehr's 11 and 12), 12 clocks and 6 ticket machines, and
`platform_edges.geojson` (a check of OSM's outlines: the kerbs lie 0.05-0.24 m from them, median).
`av_objects.geojson` by `tools/station3d_av.py dietikon`: the underground buildings, the underpasses, the platform
canopies and their pillars.

## Wädenswil (`waedenswil/`)

Made by `tools/station3d_sbb_layers.py waedenswil` (2026-12-10), as for Zürich HB: 9 sector signs and 9 sector centres
on tracks 1-3 and 9, 6 clocks and 2 ticket machines, and `platform_edges.geojson` (the kerb of track 9, 72 m, lies
along the west side of OSM's platform 1). `av_objects.geojson` by `tools/station3d_av.py waedenswil`: the underground
buildings, the underpasses and the platform canopies.

## Thalwil (`thalwil/`)

Made by `tools/station3d_sbb_layers.py thalwil` (2026-12-10), as for Zürich HB: 24 sector signs and 14 sector centres
on tracks 3-6, 9 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines: the kerbs lie
0.06-0.15 m from them, median; there is no kerb of a track 2). `av_objects.geojson` by `tools/station3d_av.py
thalwil`: the underground buildings, the underpass, the platform canopies and pillars.

## Effretikon (`effretikon/`)

Made by `tools/station3d_sbb_layers.py effretikon` (2026-12-10), as for Zürich HB: 17 sector signs and 15 sector
centres on tracks 1-3, 5 and 6, 12 clocks and 4 ticket machines, and `platform_edges.geojson` (a check of OSM's
outlines). `av_objects.geojson` by `tools/station3d_av.py effretikon`: the underground buildings, the underpass (it ends
where OSM's east stairs begin), the platform canopies and pillars.

## Bülach (`buelach/`)

Made by `tools/station3d_sbb_layers.py buelach` (2026-12-10), as for Zürich HB: 23 sector signs and 18 sector centres
on tracks 1-6, 10 clocks and 3 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines: the kerbs lie
0.03-0.19 m from them, median). `av_objects.geojson` by `tools/station3d_av.py buelach`: the underground buildings,
the underpass and the platform canopies.

## Wallisellen (`wallisellen/`)

Made by `tools/station3d_sbb_layers.py wallisellen` (2026-12-10), as for Zürich HB: 6 sector signs and 6 sector
centres on tracks 3 and 4, 5 clocks and 3 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines of
the island platforms, relations 9310569 and 9310568). `av_objects.geojson` by `tools/station3d_av.py wallisellen`:
the underground buildings, the underpasses and the platform canopies.

## Rüti ZH (`rueti/`)

Made by `tools/station3d_sbb_layers.py rueti` (2026-12-10), as for Zürich HB: 14 sector signs and 9 sector centres on
tracks 1-3, 6 clocks and 3 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines).
`av_objects.geojson` by `tools/station3d_av.py rueti`: the underground buildings, the underpasses, the platform
canopies and pillars.

## Schwerzenbach ZH (`schwerzenbach/`)

Made by `tools/station3d_sbb_layers.py schwerzenbach` (2026-12-10), as for Zürich HB: 7 sector signs and 5 sector
centres on tracks 2 and 3, 5 clocks and 3 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines).
`av_objects.geojson` by `tools/station3d_av.py schwerzenbach`: the underground buildings, the underpasses and the
platform canopies.

## Horgen (`horgen/`)

Made by `tools/station3d_sbb_layers.py horgen` (2026-12-10), as for Zürich HB: 6 sector signs and 6 sector centres on
tracks 3 and 4, 4 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's outline of the island
platform, relation 14195106: the kerbs lie 0.07-0.09 m from it, median). `av_objects.geojson` by
`tools/station3d_av.py horgen`: the underground buildings, the underpasses, the platform canopies and pillars.

## Oberglatt ZH (`oberglatt/`)

Made by `tools/station3d_sbb_layers.py oberglatt` (2026-12-10), as for Zürich HB: 21 sector signs and 18 sector
centres on tracks 1-3, 5 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines: the kerbs
lie 0.03-0.06 m from them, median). `av_objects.geojson` by `tools/station3d_av.py oberglatt`: the underground
buildings, the underpass and the platform canopies.

## Affoltern am Albis (`affoltern-albis/`)

Made by `tools/station3d_sbb_layers.py affoltern-albis` (2026-12-10), as for Zürich HB: 9 sector signs and 9 sector
centres on tracks 1-3, 7 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines: the
kerbs lie 0.04-0.13 m from them, median). `av_objects.geojson` by `tools/station3d_av.py affoltern-albis`: the
underground buildings, the underpass and the platform canopies.

## Bassersdorf (`bassersdorf/`)

Made by `tools/station3d_sbb_layers.py bassersdorf` (2026-12-10), as for Zürich HB: 8 sector signs and 6 sector
centres on tracks 2 and 3, 5 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of the
island platform, relation 9336524: the kerb of track 2 lies 0.06 m from it, median; SBB's points of track 3 do not
make one line, 504 points zigzagging over 4.6 km of path, so that kerb is no check). `av_objects.geojson` by
`tools/station3d_av.py bassersdorf`: the underground buildings, the underpass and the platform canopies.

## Pfäffikon ZH (`pfaeffikon/`)

Made by `tools/station3d_sbb_layers.py pfaeffikon` (2026-12-10), as for Zürich HB: 4 sector signs and 3 sector centres
on tracks 1 and 2, 6 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's platform lines: the
kerbs lie 0.57 and 0.32 m from them, median). `av_objects.geojson` by `tools/station3d_av.py pfaeffikon`: the
underground buildings, the underpass and the platform canopies.

## Dietlikon (`dietlikon/`)

Made by `tools/station3d_sbb_layers.py dietlikon` (2026-12-10), as for Zürich HB: 16 sector signs and 7 sector centres
on tracks 1-3, 5 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of platform 1
and of the island, relation 5763916: the kerbs lie 0.06-0.15 m from them, median). `av_objects.geojson` by
`tools/station3d_av.py dietlikon`: the underground buildings, the underpasses and the platform canopies.

## Dübendorf (`duebendorf/`)

Made by `tools/station3d_sbb_layers.py duebendorf` (2026-12-10), as for Zürich HB: 14 sector signs and 12 sector
centres on tracks 3 and 4, 4 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's outline of
the island platform, relation 9310415: the kerbs lie 0.10 m from it, median). `av_objects.geojson` by
`tools/station3d_av.py duebendorf`: the underground buildings, the underpass and the platform canopies.

## Meilen (`meilen/`)

Made by `tools/station3d_sbb_layers.py meilen` (2026-12-10), as for Zürich HB: 10 sector signs and 6 sector centres on
tracks 2 and 3, 5 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of the island
platform, relation 10875146: the kerbs lie 0.13 m from it, median, at most 0.43 m). `av_objects.geojson` by
`tools/station3d_av.py meilen`: the underground buildings, the underpasses and the platform canopies.

## Stäfa (`staefa/`)

Made by `tools/station3d_sbb_layers.py staefa` (2026-12-10), as for Zürich HB: 12 sector signs and 6 sector centres on
tracks 3 and 4, 3 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's outline of the island
platform, way 120176991: the kerbs lie 0.09-0.15 m from it, median, at most 0.2 m). `av_objects.geojson` by
`tools/station3d_av.py staefa`: the underground buildings, the underpasses and the platform canopies.

## Kloten (`kloten/`)

Made by `tools/station3d_sbb_layers.py kloten` (2026-12-10), as for Zürich HB: 4 sector signs and 4 sector centres on
tracks 3 and 4, 6 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of the island
platform, relation 9336822: the kerbs lie 0.05-0.06 m from it, median, at most 0.2 m). `av_objects.geojson` by
`tools/station3d_av.py kloten`: the underground buildings, the underpasses and the platform canopies.

## Richterswil (`richterswil/`)

Made by `tools/station3d_sbb_layers.py richterswil` (2026-12-10), as for Zürich HB: 12 sector signs and 6 sector centres
on tracks 1 and 2, 5 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of the two
platforms, ways 119925767 and 119925769: the kerbs lie 0.37-0.42 m from them, median, at most 0.9 m).
`av_objects.geojson` by `tools/station3d_av.py richterswil`: the underground buildings, the underpass and the platform
canopies.

## Männedorf (`maennedorf/`)

Made by `tools/station3d_sbb_layers.py maennedorf` (2026-12-10), as for Zürich HB: 3 sector centres on track 1, 3 clocks
and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's platform line, way 34354355: the kerb lies 0.47 m
from it, median, at most 1.3 m; 8 m of its 319 m lie beyond the line's ends). `av_objects.geojson` by
`tools/station3d_av.py maennedorf`: the underground buildings, the Brunngasse and foot tunnels under the railway, and
the platform canopies.

## Nänikon-Greifensee (`naenikon/`)

Made by `tools/station3d_sbb_layers.py naenikon` (2026-12-10), as for Zürich HB: 14 sector signs and 12 sector centres
on tracks 1 and 2, 4 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's platform lines, ways
51733545 and 97202797: the kerbs lie 0.25 m from them, median, at most 2.5 m). `av_objects.geojson` by
`tools/station3d_av.py naenikon`: the underground buildings, the underpass and the platform canopies.

## Rümlang (`ruemlang/`)

Made by `tools/station3d_sbb_layers.py ruemlang` (2026-12-10), as for Zürich HB: 14 sector signs and 12 sector centres on
tracks 3 and 4, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of the island
platform, relation 9341106: the kerbs lie 0.06-0.15 m from it, median, at most 0.5 m). `av_objects.geojson` by
`tools/station3d_av.py ruemlang`: the underground buildings, the underpass and the platform canopies.

## Uetikon (`uetikon/`)

Made by `tools/station3d_sbb_layers.py uetikon` (2026-12-10), as for Zürich HB: 14 sector signs and 9 sector centres on
tracks 1, 2 and 3, 4 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's platform line of
platform 1, way 72016759, and outline of the island platform, way 115613723: the kerbs lie 0.52 m and 0.10-0.12 m from
them, median, at most 0.6 m). `av_objects.geojson` by `tools/station3d_av.py uetikon`: the underground buildings, the
underpasses and the platform canopies.

## Birmensdorf ZH (`birmensdorf/`)

Made by `tools/station3d_sbb_layers.py birmensdorf` (2026-12-10), as for Zürich HB: 10 sector signs and 6 sector centres
on tracks 1 and 2, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of the two
platforms, ways 81676806 and 42746217: the kerbs lie 0.07-0.09 m from them, median, at most 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py birmensdorf`: the underground buildings, the underpass and the platform
canopies.

## Kilchberg ZH (`kilchberg/`)

Made by `tools/station3d_sbb_layers.py kilchberg` (2026-12-10), as for Zürich HB: 9 sector signs and 5 sector centres on
tracks 1 and 2, 3 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines of the two
platforms, ways 111640631 and 111640647: the kerbs lie 0.03-0.11 m from them, median, at most 0.3 m).
`av_objects.geojson` by `tools/station3d_av.py kilchberg`: the underground buildings, the two underpasses and the
platform canopies.

## Herrliberg-Feldmeilen (`herrliberg/`)

Made by `tools/station3d_sbb_layers.py herrliberg` (2026-12-10), as for Zürich HB: 12 sector signs and 6 sector centres
on tracks 2 and 3, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of the island
platform, relation 8742910: the kerbs lie 0.53-0.63 m from it, median, at most 0.8 m).
`av_objects.geojson` by `tools/station3d_av.py herrliberg`: the underground buildings, the underpasses and the cycle-path
tunnels, and the platform canopies.

## Erlenbach ZH (`erlenbach/`)

Made by `tools/station3d_sbb_layers.py erlenbach` (2026-12-10), as for Zürich HB: 8 sector signs and 6 sector centres on
tracks 2 and 3, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of the island
platform, way 115537869: the kerbs lie 0.40-0.66 m from it, median, at most 1.5 m).
`av_objects.geojson` by `tools/station3d_av.py erlenbach`: the underground buildings, the underpass and the platform
canopies.

## Oberwinterthur (`oberwinterthur/`)

Made by `tools/station3d_sbb_layers.py oberwinterthur` (2026-12-10), as for Zürich HB: 11 sector signs and 12 sector
centres on tracks 3 and 4, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of the
island platform, ways 75330118 and 251424762: the kerbs lie 0.03-0.08 m from them, median, at most 0.1 m). SBB's data
has no kerb on track 2.
`av_objects.geojson` by `tools/station3d_av.py oberwinterthur`: the underground buildings, the underpasses and the
platform canopies.

## Bonstetten-Wettswil (`bonstetten/`)

Made by `tools/station3d_sbb_layers.py bonstetten` (2026-12-10), as for Zürich HB: 6 sector signs and 6 sector centres on
tracks 2 and 3, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of the island
platform, way 73735845: the kerbs lie 0.15 and 0.07 m from it, median, at most 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py bonstetten`: the underground buildings, the underpass and the platform
canopies.

## Dielsdorf (`dielsdorf/`)

Made by `tools/station3d_sbb_layers.py dielsdorf` (2026-12-10), as for Zürich HB: 6 sector signs and 6 sector centres on
tracks 2 and 3, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of the island
platform, relation 9363956: the kerbs lie 0.05-0.09 m from it, median, at most 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py dielsdorf`: the underground buildings, the underpasses and the platform
canopies.

## Fehraltorf (`fehraltorf/`)

Made by `tools/station3d_sbb_layers.py fehraltorf` (2026-12-10), as for Zürich HB: 8 sector signs and 6 sector centres on
tracks 1 and 2, 7 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines of the two
platforms, ways 108748089 and 108748088: the kerbs lie 0.01-0.02 m from them, median, at most 0.1 m).
`av_objects.geojson` by `tools/station3d_av.py fehraltorf`: the underground buildings, the underpass and the platform
canopies.

## Rüschlikon (`rueschlikon/`)

Made by `tools/station3d_sbb_layers.py rueschlikon` (2026-12-10), as for Zürich HB: 14 sector signs and 12 sector centres on
tracks 1 and 2, 2 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines of the two
platforms, ways 111698538 and 113971013: the kerbs lie 0.03-0.07 m from them, median, at most 0.1 m).
`av_objects.geojson` by `tools/station3d_av.py rueschlikon`: the underground buildings, the underpasses and the platform
canopies.

## Andelfingen (`andelfingen/`)

Made by `tools/station3d_sbb_layers.py andelfingen` (2026-12-10): no sector signs (SBB lists none here), 2 clocks and
1 ticket machine, and `platform_edges.geojson` (a check of OSM's platform lines, ways 116726857 and 116726858: the kerbs
lie 0.17-0.28 m from them, median, at most 0.9 m). `av_objects.geojson` by `tools/station3d_av.py andelfingen`: the
underground buildings, the underpasses and the platform canopies.

## Buchs-Dällikon (`buchs-daellikon/`)

Made by `tools/station3d_sbb_layers.py buchs-daellikon` (2026-12-10), as for Zürich HB: 3 sector signs and 2 sector
centres on track 1, 1 clock and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of the platform,
way 114321370: the kerb lies 0.29 m from it, median, at most 0.6 m). `av_objects.geojson` by `tools/station3d_av.py
buchs-daellikon`: the underground buildings, the underpass and the platform canopies.

## Winterthur Seen (`winterthur-seen/`)

Made by `tools/station3d_sbb_layers.py winterthur-seen` (2026-12-10), as for Zürich HB: 14 sector signs and 12 sector
centres on tracks 1 and 2, 5 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines of the
platforms, ways 80992545 and 80992538: the kerbs lie 0.14 and 0.17 m from them, median, at most 0.5 m).
`av_objects.geojson` by `tools/station3d_av.py winterthur-seen`: the underground buildings, the underpass and the
platform canopies.

## Horgen Oberdorf (`horgen-oberdorf/`)

Made by `tools/station3d_sbb_layers.py horgen-oberdorf` (2026-12-10), as for Zürich HB: no sector signs, 1 clock and 1
ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of the platforms, ways 111842105 and 1572452221:
the kerbs of tracks 3 and 1 lie 0.18 and 0.75 m from them, median, at most 0.5 and 1.2 m). `av_objects.geojson` by
`tools/station3d_av.py horgen-oberdorf`: the underground buildings, the underpass and the platform canopies.

## Hedingen (`hedingen/`)

Made by `tools/station3d_sbb_layers.py hedingen` (2026-12-10), as for Zürich HB: 10 sector signs and 6 sector centres on
tracks 1 and 2, 4 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of the two
platforms, ways 117106257 and 117106258: the kerbs lie 0.02-0.08 m from them, median, at most 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py hedingen`: the underground buildings, the underpasses and the platform
canopies.

## Urdorf (`urdorf/`)

Made by `tools/station3d_sbb_layers.py urdorf` (2026-12-10), as for Zürich HB: 10 sector signs and 6 sector centres on
tracks 1 and 2, 5 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of the two
platforms, ways 86039490 and 86039482: the kerbs lie 0.05 m from them, median, at most 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py urdorf`: the underground buildings, the underpass and the platform
canopies.

## Illnau (`illnau/`)

Made by `tools/station3d_sbb_layers.py illnau` (2026-12-10), as for Zürich HB: 6 sector signs and 6 sector centres on
tracks 1 and 2, 2 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of the two
platforms, ways 108728025 and 323016015: the kerbs lie 0.09 and 0.03 m from them, median, at most 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py illnau`: the underground buildings, the underpass and the platform
canopy.

## Opfikon (`opfikon/`)

Made by `tools/station3d_sbb_layers.py opfikon` (2026-12-10), as for Zürich HB: 0 sector signs (SBB lists 8 sector
boards at Opfikon without track numbers, left out), 7 clocks and 1 ticket machine, and `platform_edges.geojson` (a
check of OSM's outlines of the island platform, relation 5763755 and way 108032638: the kerbs lie 0.76 and 0.90 m from
them, median, at most 1.9 m).
`av_objects.geojson` by `tools/station3d_av.py opfikon`: the underground structures and canopies round the station.

## Eglisau (`eglisau/`)

Made by `tools/station3d_sbb_layers.py eglisau` (2026-12-10), as for Zürich HB: 20 sector signs and 17 sector centres
on tracks 1, 2 and 3, 6 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side
platform 1, way 120840190, and island platform 2/3, relation 13386784: the kerbs lie 0.02-0.07 m from them, median, at
most 0.3 m).
`av_objects.geojson` by `tools/station3d_av.py eglisau`: the underground buildings, the underpass and the platform
canopies.

## Niederhasli (`niederhasli/`)

Made by `tools/station3d_sbb_layers.py niederhasli` (2026-12-10), as for Zürich HB: 3 sector signs and 3 sector centres
on track 1, 1 clock and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of platform 1, way
117969703: the kerb lies 0.04 m from it, median, at most 0.1 m).
`av_objects.geojson` by `tools/station3d_av.py niederhasli`: the underground structures and the underpasses.

## Uerikon (`uerikon/`)

Made by `tools/station3d_sbb_layers.py uerikon` (2026-12-10), as for Zürich HB: 8 sector signs and 6 sector centres on
tracks 2 and 3, 3 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's outline of island platform
2/3, way 120183207: the kerbs lie 0.02 and 0.18 m from it, median, at most 0.3 m).
`av_objects.geojson` by `tools/station3d_av.py uerikon`: the underground buildings, the underpass and the platform
canopies.

## Urdorf Weihermatt (`urdorf-weihermatt/`)

Made by `tools/station3d_sbb_layers.py urdorf-weihermatt` (2026-12-10), as for Zürich HB: 10 sector signs and 6 sector
centres on tracks 1 and 2, 4 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of the
two platforms, ways 81626679 and 81626696: the kerbs lie 0.06 m from them, median, at most 0.2 and 0.3 m).
`av_objects.geojson` by `tools/station3d_av.py urdorf-weihermatt`: the underground structures, the underpass and the
platform canopy.

## Elgg (`elgg/`)

Made by `tools/station3d_sbb_layers.py elgg` (2026-12-10), as for Zürich HB: 12 sector signs and 10 sector centres on
tracks 2 and 3, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of island platform
2/3, relation 8419372: the kerbs lie 0.04 and 0.06 m from it, median, at most 0.1 and 0.2 m; SBB lists no kerb for track
1).
`av_objects.geojson` by `tools/station3d_av.py elgg`: the underground buildings, the underpass and the platform
canopies.

## Marthalen (`marthalen/`)

Made by `tools/station3d_sbb_layers.py marthalen` (2026-12-10), as for Zürich HB: 4 sector signs and 4 sector centres on
tracks 1 and 2, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of the two
platforms, ways 259265900 and 259265901: the kerbs lie 0.08 and 0.07 m from them, median, at most 0.4 and 0.1 m).
`av_objects.geojson` by `tools/station3d_av.py marthalen`: the underground structures, the underpasses and the platform
canopies.

## Rafz (`rafz/`)

Made by `tools/station3d_sbb_layers.py rafz` (2026-12-10), as for Zürich HB: 6 sector signs and 6 sector centres on
tracks 3 and 4, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of island
platform 3/4, way 120856967: the kerbs lie 0.14 and 0.10 m from it, median, at most 0.3 and 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py rafz`: the underground structures, the underpass and the platform and
bus-station canopies.

## Zollikon (`zollikon/`)

Made by `tools/station3d_sbb_layers.py zollikon` (2026-12-10), as for Zürich HB: 8 sector signs and 4 sector centres on
tracks 2 and 3, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of island
platform 2/3, way 108005065: the kerbs lie 0.08 and 0.05 m from it, median, at most 0.4 and 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py zollikon`: the underground structures, the underpasses and the platform
canopies.

## Hüntwangen-Wil (`huentwangen-wil/`)

Made by `tools/station3d_sbb_layers.py huentwangen-wil` (2026-12-10), as for Zürich HB: 8 sector signs and 6 sector
centres on tracks 3 and 4, 3 clocks (one on the west station building beyond 15 m of any walkable area, left out by the
builder) and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of island platform 3/4, way
104373913: the kerbs lie 0.07 and 0.20 m from it, median, at most 0.2 and 0.4 m).
`av_objects.geojson` by `tools/station3d_av.py huentwangen-wil`: the underground structures, the underpass and the
canopies.

## Küsnacht Goldbach (`kuesnacht-goldbach/`)

Made by `tools/station3d_sbb_layers.py kuesnacht-goldbach` (2026-12-10), as for Zürich HB: 14 sector signs and 6 sector
centres on tracks 1 and 2, 2 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of
side platforms 1 and 2, ways 108005068 and 108005066: the kerbs lie 0.10 and 0.04 m from them, median, at most 0.3 and
0.2 m).
`av_objects.geojson` by `tools/station3d_av.py kuesnacht-goldbach`: the underground structures, the underpass and the
shelters.

## Henggart (`henggart/`)

Made by `tools/station3d_sbb_layers.py henggart` (2026-12-10): no sector signs (SBB lists none here), 2 clocks and 1
ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side platforms 1 and 2, ways 116725378 and
116725377: the kerbs lie 0.93 and 0.69 m from them, median, at most 1.2 and 0.9 m).
`av_objects.geojson` by `tools/station3d_av.py henggart`: the underground structures, the underpass and the platform and
bus-station canopies.

## Niederglatt ZH (`niederglatt/`)

Made by `tools/station3d_sbb_layers.py niederglatt` (2026-12-10), as for Zürich HB: 14 sector signs and 12 sector
centres on tracks 5 and 6, 3 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of
island platform 5/6, relation 9349350: the kerbs lie 0.05 and 0.03 m from it, median, at most 0.2 and 0.3 m).
`av_objects.geojson` by `tools/station3d_av.py niederglatt`: the underground structures, the underpasses and the
platform and west canopies.

## Otelfingen (`otelfingen/`)

Made by `tools/station3d_sbb_layers.py otelfingen` (2026-12-10), as for Zürich HB: 6 sector signs and 6 sector centres
on tracks 1 and 2, 1 clock and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side
platforms 1 and 2, ways 114392893 and 114392894: the kerbs lie 0.09 and 0.07 m from them, median, at most 0.1 and
0.2 m).
`av_objects.geojson` by `tools/station3d_av.py otelfingen`: the underground structures, the underpass and the platform
canopies.

## Seuzach (`seuzach/`)

Made by `tools/station3d_sbb_layers.py seuzach` (2026-12-10), as for Zürich HB: 9 sector signs and 6 sector centres on
tracks 1 and 2, 4 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side
platforms 1 and 2, ways 116582443 and 116582447: the kerbs lie 0.04 and 0.10 m from them, median, at most 0.1 and
0.2 m).
`av_objects.geojson` by `tools/station3d_av.py seuzach`: the underground structures, the underpass and the platform and
bus-bay canopies.

## Knonau (`knonau/`)

Made by `tools/station3d_sbb_layers.py knonau` (2026-12-10), as for Zürich HB: 7 sector signs and 6 sector centres on
tracks 1 and 2, 4 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side
platforms 1 and 2, ways 117181290 and 117181291: the kerbs lie 0.11 and 0.04 m from them, median, at most 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py knonau`: the underground structures, the underpass and the platform
canopies.

## Steinmaur (`steinmaur/`)

Made by `tools/station3d_sbb_layers.py steinmaur` (2026-12-10), as for Zürich HB: 3 sector signs and 3 sector centres
on track 1, 1 clock and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of platform 1, way
118037764: the kerb lies 0.12 m from it, median, at most 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py steinmaur`: the underground structures, the underpass and the canopies.

## Winkel am Zürichsee (`winkel-am-zuerichsee/`)

Made by `tools/station3d_sbb_layers.py winkel-am-zuerichsee` (2026-12-10), as for Zürich HB: 8 sector signs and 6 sector
centres on tracks 1 and 2 (2 moved onto their platform by the builder), 2 clocks and 1 ticket machine, and
`platform_edges.geojson` (a check of OSM's outlines of side platforms 1 and 2, ways 115548968 and 115548953: the kerbs
lie 0.60 and 0.09 m from them, median, at most 0.9 and 0.7 m).
`av_objects.geojson` by `tools/station3d_av.py winkel-am-zuerichsee`: the underground structures, the Islersteig and
Seestrasse underpasses and the canopy.

## Winterthur Wallrüti (`winterthur-wallrueti/`)

Made by `tools/station3d_sbb_layers.py winterthur-wallrueti` (2026-12-10), as for Zürich HB: 3 sector signs and 3 sector
centres on track 1 (3 moved onto their platform by the builder), 2 clocks and 1 ticket machine, and
`platform_edges.geojson` (a check of OSM's outline of platform 1, way 116236425: the kerb lies 0.05 m from it, median,
at most 0.1 m).
`av_objects.geojson` by `tools/station3d_av.py winterthur-wallrueti`: the underground structures, the Stofflerenweg
underpass and the canopies.

## Glattfelden (`glattfelden/`)

Made by `tools/station3d_sbb_layers.py glattfelden` (2026-12-10), as for Zürich HB: 8 sector signs and 6 sector centres
on tracks 1 and 2, 2 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of island
platform 1/2, relation 13386626: the P 20 kerbs lie 0.11 and 0.06 m from it, median, at most 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py glattfelden`: the underpass and the platform and bus-stop canopies.

## Winterthur Hegi (`winterthur-hegi/`)

Made by `tools/station3d_sbb_layers.py winterthur-hegi` (2026-12-10): no sector signs (SBB lists none here), 4 clocks
and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side platforms 1 and 2, ways 37378164
and 37378174: the P 55 kerbs lie 0.02 and 0.06 m from them, median, at most 0.1 and 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py winterthur-hegi`: the underground structures, the underpass beneath the
railway bridges and the platform canopies.

## Samstagern (`samstagern/`)

Made by `tools/station3d_sbb_layers.py samstagern` (2026-12-10): SBB publishes no sector signs, clocks or ticket
machines for this SOB station, so the three files are empty; `platform_edges.geojson` checks OSM's bare-line platform 1
(way 122024152: P 25 kerb lies 0.55 m from it, median, at most 0.6 m) and island platform 2/3 (ways 122024122 and
168289132: P 55 kerbs lie 0.12 and 0.04 m from them, median, at most 0.3 and 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py samstagern`: the underground structures, the underpass and the platform
canopies.

## Feldbach (`feldbach/`)

Made by `tools/station3d_sbb_layers.py feldbach` (2026-12-10), as for Zürich HB: 8 sector signs and 6 sector centres on
tracks 2 and 3 (3 moved onto their OSM platform by the builder), 3 clocks and 1 ticket machine, and
`platform_edges.geojson` (a check of OSM's bare-line platform 2, way 114315574, and outline of platform 3, way
114315576: the P 55 kerbs lie 0.51 and 0.09 m from them, median, at most 0.6 and 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py feldbach`: the underground structures, the underpass and the platform
canopies.

## Au ZH (`au-zh/`)

Made by `tools/station3d_sbb_layers.py au-zh` (2026-12-10), as for Zürich HB: 8 sector signs and 6 sector centres on
tracks 3 and 4 (0 moved onto their OSM platform by the builder), 3 clocks and 1 ticket machine, and
`platform_edges.geojson` (a check of OSM's island platform 3/4, way 100262331: the P 55 kerbs lie 0.16 and 0.10 m from
it, median, at most 0.3 and 0.3 m).
`av_objects.geojson` by `tools/station3d_av.py au-zh`: the underground structures, the underpass and the platform
canopies.

## Sennhof-Kyburg (`sennhof-kyburg/`)

Made by `tools/station3d_sbb_layers.py sennhof-kyburg` (2026-12-10): no sector signs (SBB lists none here), 2 clocks
and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side platforms 1 and 2, ways 90278169
and 662714181: the kerbs lie 0.03 and 0.08 m from them, median, at most 0.1 m).
`av_objects.geojson` by `tools/station3d_av.py sennhof-kyburg`: the underground structures, the underpass and the
canopies.

## Wiesendangen (`wiesendangen/`)

Made by `tools/station3d_sbb_layers.py wiesendangen` (2026-12-10): 12 sector signs, 10 sector centres on tracks 2 and 3
(none moved), 2 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's multipolygon outline of
island platform 2/3, relation 9200350: the kerbs lie 0.14 and 0.08 m from it, median, at most 0.3 m).
`av_objects.geojson` by `tools/station3d_av.py wiesendangen`: the underground structures, the underpass and the canopies.

## Niederweningen Dorf (`niederweningen-dorf/`)

Made by `tools/station3d_sbb_layers.py niederweningen-dorf` (2026-12-10): 3 sector signs, 3 sector centres on track 1
(3 moved onto their platform by the builder), 1 clock and 1 ticket machine, and `platform_edges.geojson` (a check of
OSM's outline of side platform 1, way 118040024: the kerb lies 0.23 m from it, median, at most 0.3 m).
`av_objects.geojson` by `tools/station3d_av.py niederweningen-dorf`: the underground structures, the underpass and the
canopies.

## Rikon (`rikon/`)

Made by `tools/station3d_sbb_layers.py rikon` (2026-12-10): no sector signs (SBB lists none here), 2 clocks and 2
ticket machines, and `platform_edges.geojson` (a check of OSM's outlines of side platforms 1 and 2, ways 104640748 and
236590471: the kerbs lie 0.23 and 0.07 m from them, median, at most 0.4 m).
`av_objects.geojson` by `tools/station3d_av.py rikon`: the underground structures, the underpass and the canopies.

## Dachsen (`dachsen/`)

Made by `tools/station3d_sbb_layers.py dachsen` (2026-12-10): no sector signs (SBB lists none here), 2 clocks and 1
ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side platforms 1 and 2, ways 116950941 and
116950942: the kerbs lie 0.27 and 0.02 m from them, median, at most 0.7 m).
`av_objects.geojson` by `tools/station3d_av.py dachsen`: the underground structures, the Hindergartenstrasse underpass
and the canopies.

## Burghalden (`burghalden/`)

Made by `tools/station3d_sbb_layers.py burghalden` (2026-12-10): no sector signs, clocks or ticket machines (SOB
station), and `platform_edges.geojson` (SBB BehiG kerbs for tracks 1 and 2).
`platform_outlines.geojson` by `tools/station3d_av.py --platforms burghalden`: surveyed AV Kanton Zürich `Bahnsteig`
polygons for platforms 1 (525 m²) and 2 (379 m²), because OSM maps both platforms only as lines (kerbs lie 0.23 and
0.02 m from them, median, at most 0.4 m).
`av_objects.geojson` by `tools/station3d_av.py burghalden`: the underground structures, the underpass and the canopies.

## Kemptthal (`kemptthal/`)

Made by `tools/station3d_sbb_layers.py kemptthal` (2026-12-10), as for Zürich HB: 9 sector signs and 7 sector centres on
tracks 2 and 3 (2 moved onto their OSM platform by the builder), 2 clocks and 1 ticket machine, and
`platform_edges.geojson` (a check of OSM's island platform 2/3, relation 9082750: the P 55 kerbs lie 0.06 and 0.05 m
from it, median, at most 0.1 and 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py kemptthal`: the canopies (AV Kanton Zürich predates the 2023–2024
underpass rebuild, so the old tunnel lies north of the rebuilt passage).

## Aathal (`aathal/`)

Made by `tools/station3d_sbb_layers.py aathal` (2026-12-10), as for Zürich HB: 10 sector signs and 6 sector centres on
tracks 1 and 2 (0 moved onto their OSM platform by the builder), 1 clock and 1 ticket machine, and
`platform_edges.geojson` (a check of OSM's island platform 1/2, relation 9307175: the P 55 kerbs lie 0.14 and 0.08 m
from it, median, at most 0.3 m).
`av_objects.geojson` by `tools/station3d_av.py aathal`: the underpass walls/floor fill and the platform canopy.

## Otelfingen Golfpark (`otelfingen-golfpark/`)

Made by `tools/station3d_sbb_layers.py otelfingen-golfpark` (2026-12-10), as for Zürich HB: 7 sector signs and 6 sector
centres on track 1 (0 moved onto their OSM platform by the builder), 2 clocks and 1 ticket machine, and
`platform_edges.geojson` (a check of OSM's platform 1, way 114388465: the P 55 kerb lies 0.03 m from it, median, at most
0.1 m).
`av_objects.geojson` by `tools/station3d_av.py otelfingen-golfpark`: the underpass wall/floor fill and the platform
canopy.

## Winterthur Töss (`winterthur-toess/`)

Made by `tools/station3d_sbb_layers.py winterthur-toess` (2026-12-10): no sector signs (SBB lists none here), 1 clock
and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's platforms 2, 3 and 4, ways 118302643, 118302644
and 118302646: the P 20–P 35 kerbs lie 0.19, 0.22 and 0.11 m from them, median, at most 0.3, 0.3 and 0.1 m).
`av_objects.geojson` by `tools/station3d_av.py winterthur-toess`: the underground structures and the cross-track
underpass walls.

## Räterschen (`raeterschen/`)

Made by `tools/station3d_sbb_layers.py raeterschen` (2026-12-10): 10 sector signs, 8 sector centres on tracks 1 and 2
(none moved), 2 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side platforms
1 and 2, ways 120595009 and 120595010: the P 55 kerbs lie 0.08 and 0.32 m from them, median, at most 0.3 and 0.6 m).
`av_objects.geojson` by `tools/station3d_av.py raeterschen`: the underground structures, the underpass and the canopies.

## Rämismühle-Zell (`raemismuehle-zell/`)

Made by `tools/station3d_sbb_layers.py raemismuehle-zell` (2026-12-10): no sector signs (SBB lists none here), 1 clock
and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outline of side platform 1, way 236579471: the P 55
kerb lies 0.04 m from it, median, at most 0.1 m).
`av_objects.geojson` by `tools/station3d_av.py raemismuehle-zell`: the underground structures, the underpass and the
canopies.

## Stammheim (`stammheim/`)

Made by `tools/station3d_sbb_layers.py stammheim` (2026-12-10): no sector signs (SBB lists none here), 3 clocks and 1
ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side platforms 1 and 2, ways 237728308 and
237728307: the P 55 kerbs lie 0.07 and 0.09 m from them, median, at most 0.2 and 0.1 m).
`av_objects.geojson` by `tools/station3d_av.py stammheim`: the underground structures, the underpass and the canopies.

## Schottikon (`schottikon/`)

Made by `tools/station3d_sbb_layers.py schottikon` (2026-12-10): no sector signs (SBB lists none here), 3 clocks and 1
ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side platforms 1 and 2, ways 120600874 and
135330640: the P 55 kerbs lie 0.08 and 0.14 m from them, median, at most 0.1 and 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py schottikon`: the underground structures, the underpass walls/floor fills
and the canopies.

## Tann-Dürnten (`tann-duernten/`)

Made by `tools/station3d_sbb_layers.py tann-duernten` (2026-12-10): 8 sector signs, 6 sector centres on tracks 1 and 2
(2 moved onto their platform by the builder), 2 clocks and 1 ticket machine, and `platform_edges.geojson` (a check of
OSM's outlines of elevated side platforms 1 and 2, ways 687313981 and 687313984: the P 55 kerbs lie 0.06 and 0.28 m from
them, median, at most 0.1 and 0.4 m).
`av_objects.geojson` by `tools/station3d_av.py tann-duernten`: the underground structures, the Hauptstrasse sidewalk
portals, the west pedestrian underpass walls/floor fills and the canopies.

## Reutlingen (`reutlingen/`)

Made by `tools/station3d_sbb_layers.py reutlingen` (2026-12-10): 7 sector signs, 6 sector centres on track 1 (3 moved
onto their platform by the builder), 1 clock and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's
outline of side platform 1, way 96321297: the P 55 kerb lies 0.11 m from it, median, at most 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py reutlingen`: the underground structures, the Randbühlstrasse underpass
walls/floor fills and the platform canopy.

## Langwiesen (`langwiesen/`)

Made by `tools/station3d_sbb_layers.py langwiesen` (2026-12-10): no sector signs (SBB lists none here), 1 clock and 1
ticket machine, and `platform_edges.geojson` (a check of OSM's outline of side platform 1, way 236831893: the P 55 kerb
lies 0.06 m from it, median, at most 0.2 m).
`av_objects.geojson` by `tools/station3d_av.py langwiesen`: the underground structures, the railway-bridge underpass and
the canopies.

## Saland (`saland/`)

Made by `tools/station3d_sbb_layers.py saland` (2026-12-10): 2 sector signs on track 1 (no sector centres listed), 2
clocks and 1 ticket machine, and `platform_edges.geojson` (a check of OSM's outlines of side platforms 1 and 2, ways
236297572 and 662914821: the P 55 kerbs lie 0.03 and 0.03 m from them, median, at most 0.1 m).
`av_objects.geojson` by `tools/station3d_av.py saland`: the underground structures, the underpass and the canopies.

## Grüenfeld (`grueenfeld/`)

Made by `tools/station3d_sbb_layers.py grueenfeld` (2026-12-10): no sector signs, clocks or ticket machines (SOB
station), and `platform_edges.geojson` (a check of OSM's outline of side platform 1, way 121993288: the P 55 kerb lies
0.02 m from it, median, at most 0.1 m).
`av_objects.geojson` by `tools/station3d_av.py grueenfeld`: the underground structures, the underpass and the canopies.

## Adliswil (`adliswil/`)

Made by `tools/station3d_sbb_layers.py adliswil` (2026-12-10): no sector signs, clocks or ticket machines (SZU station,
outside SBB's lists).
`av_objects.geojson` by `tools/station3d_av.py adliswil`: the underground structures, the underpass and the canopies.

## Langnau-Gattikon (`langnau-gattikon/`)

Made by `tools/station3d_sbb_layers.py langnau-gattikon` (2026-12-10): no sector signs, clocks or ticket machines (SZU
station, outside SBB's lists).
`av_objects.geojson` by `tools/station3d_av.py langnau-gattikon`: the underground structures, the underpasses and the
canopies.

## Sood-Oberleimbach (`sood-oberleimbach/`)

Made by `tools/station3d_sbb_layers.py sood-oberleimbach` (2026-12-10): no sector signs, clocks or ticket machines (SZU
station, outside SBB's lists).
`av_objects.geojson` by `tools/station3d_av.py sood-oberleimbach`: the pillars and the platform canopy.

## Wildpark-Höfli (`wildpark-hoefli/`)

Made by `tools/station3d_sbb_layers.py wildpark-hoefli` (2026-12-10): no sector signs, clocks or ticket machines (SZU
station, outside SBB's lists).
`av_objects.geojson` by `tools/station3d_av.py wildpark-hoefli`: the underpass walls and floor fill.

## Sihlau (`sihlau/`)

Made by `tools/station3d_sbb_layers.py sihlau` (2026-12-10): no sector signs, clocks or ticket machines (SZU station,
outside SBB's lists).
`av_objects.geojson` by `tools/station3d_av.py sihlau`: the underpass walls and floor fill.

## Biel/Bienne (`biel/`)

Made by `tools/station3d_sbb_layers.py biel` (2026-12-10), as for Zürich HB: 36 sector signs and 34 sector centres on
tracks 1–7 and 9–10 (2 moved onto their OSM platform by the builder; no SBB signs on ASm narrow-gauge track 11),
14 clocks and 7 ticket machines, all in one SBB section (`Biel/Bienne`), and `platform_edges.geojson` (a check of OSM's
outlines of platforms 1, 2/3, 4/5, 6/7 and 9/10, relations 10216208–10216212: the P 55 kerbs lie 0.03–0.19 m from them,
median, at most 0.4 m).
`av_objects.geojson` by `tools/station3d_av.py biel` (Amtliche Vermessung Kanton Bern): the platform canopies, the
station building glass canopy and Carterminal shelter (7 canopies on levels 0 and 1; the underpasses sit at street
level 0, so no underground wall layer is emitted).

## Renens VD (`renens/`)

Made by `tools/station3d_sbb_layers.py renens` (2026-12-10), as for Zürich HB: 48 sector signs (border-style, as at
Lausanne and Genève) and 43 sector centres on tracks 1–5 and 7 (5 moved onto their OSM platform by the builder; no SBB
signs on the m1 light-rail platforms), 12 clocks and 5 ticket machines, all in one SBB section (`Renens VD`), and
`platform_edges.geojson` (a check of OSM's outlines of platforms 1, 2/3, 4/5 and 7, ways 133857437 and 1267796002 and
relations 9909541–9909542: the P 55 kerbs lie 0.07–0.13 m from them, median, at most 0.5 m). No cadastral survey:
Canton Vaud does not publish its Amtliche Vermessung openly on geodienste.ch (WFS access requires cantonal release).

## St. Gallen (`st-gallen/`)

Made by `tools/station3d_sbb_layers.py st-gallen` (2026-12-10), as for Zürich HB: 49 sector signs and 42 sector centres
on tracks 1–7 (4 moved onto their OSM platform by the builder; no SBB signs on Appenzeller Bahnen tracks 11–12), 21
clocks and 9 ticket machines (across `St. Gallen` and `St. Gallen AB`, all at ground level), and
`platform_edges.geojson` (a check of OSM's outlines of platforms 1, 2/3, 4/5 and 6/7, relations 5623005–5623007 and
8289655: the P 55 kerbs lie 0.06–0.79 m from them, median, at most 1.3 m on track 2, with 0 m extending past the OSM
platform ends). No cadastral survey: Canton St. Gallen's AV on geodienste.ch carries no open-data licence and its
cantonal terms (AGB §18) forbid redistributing downloaded data without express permission.

## Zug (`zug/`)

Made by `tools/station3d_sbb_layers.py zug` (2026-12-10): 26 sector signs, 26 sector centres on tracks 1–7 (1 moved onto
its platform by the builder), 21 clocks and 6 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines
of elevated platforms 1/2, 3/4, 5/6 and 7: the P 55 kerbs lie 0.06–0.17 m from them, median, and track 7's kerb extends
OSM's side platform 7, way 34349749, by 45 m northwards).
`av_objects.geojson` by `tools/station3d_av.py zug` (Amtliche Vermessung Kanton Zug, open via geodienste.ch under
opendata.swiss free terms): 6 measured walls (129 m), 8 floor fills (73 m²) and 11 canopies.

## Baden (`baden/`)

Made by `tools/station3d_sbb_layers.py baden` (2026-12-10): 20 sector signs, 20 sector centres on tracks 1–5 (none
moved), 11 clocks and 5 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines of platforms 1, 2/3
and 4/5: the P 55 kerbs lie 0.06–0.18 m from them, median, at most 0.3–0.7 m).
`av_objects.geojson` by `tools/station3d_av.py baden` (Amtliche Vermessung Kanton Aargau, open via geodienste.ch under
opendata.swiss free terms): 32 measured walls (238 m), 30 floor fills (182 m²) and 4 canopies; its three 29.5 m `Mauer`
ramp troughs also confirm the real 42.2–45.0 m length of the Main Underpass ramps to platforms 2/3, 4/5 and Bahnhof
West.

## Rapperswil SG (`rapperswil/`)

Made by `tools/station3d_sbb_layers.py rapperswil` (2026-12-10): 19 sector signs, 19 sector centres on tracks 1–7 (none
moved), 12 clocks and 2 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines of platforms 1, 2/3,
4/5 and 6/7: the P 55 kerbs lie 0.06–0.19 m from them, median, at most 0.2–0.5 m).
No `av_objects.geojson`: Canton St. Gallen's cadastral survey on geodienste.ch is subject to cantonal AGB
(`sg.ch/bauen/geoinformation/datenbezug/agb.html`, clause 18b) requiring express permission for redistribution rather
than opendata.swiss free terms.

## Lugano (`lugano/`)

Made by `tools/station3d_sbb_layers.py lugano` (2026-12-10), as for Zürich HB: 30 sector signs and 25 sector centres on
tracks 1–4 (2 moved onto their OSM platform by the builder; no SBB signs on FLP track 11), 13 clocks and 7 ticket
machines, and `platform_edges.geojson` (a check of OSM's outlines of platforms 1, 2/3 and 4, ways 619424793, 1455792276,
368958158 and relation 8590259: the P 55 kerbs lie 0.13–0.36 m from them, median, at most 0.4 m, with 0 m extending past
the OSM platform ends). `av_objects.geojson` by `tools/station3d_av.py lugano` (Misurazione ufficiale Cantone Ticino,
2026-12-13): 23 measured underground walls (195 m), 16 floor fills (147 m²) and 9 canopies.

## Thun (`thun/`)

Made by `tools/station3d_sbb_layers.py thun` (2026-12-10): no SBB sector signs (SBB lists none at Thun), 13 clocks and
7 ticket machines, and `platform_edges.geojson` (a check of OSM's outlines of platforms 1/16/18, 2/3 and 4/5, relations
7078740, 7078739 and 16203972: the P 55 kerbs on tracks 1, 2, 4, 5, 16 and 18 and P 35 kerb on track 3 lie 0.02–0.20 m
from them, median, at most 0.4 m, with 0 m extending past the OSM platform ends).
`av_objects.geojson` by `tools/station3d_av.py thun` (Amtliche Vermessung Kanton Bern): 13 measured underground walls
(221 m) and 8 floor fills (151 m²) along the main and north underpasses, plus 7 platform and bus-station canopies.

## Fribourg/Freiburg (`fribourg/`)

Made by `tools/station3d_sbb_layers.py fribourg` (2026-12-10), as for Zürich HB: 24 sector signs (border-style, as at
Lausanne, Genève and Renens VD) and 22 sector centres on tracks 1, 2, 3 and 5 (0 moved onto their OSM platform by the
builder; SBB lists no sector signs on track 4), 12 clocks and 5 ticket machines, and `platform_edges.geojson` (a check
of OSM's outlines of platforms 1, 2/3 and 4/5, way 193652542 and relations 13393464 and 13393463: the P 55 kerbs lie
0.13–0.59 m from them, median, at most 0.3–0.8 m on tracks 1, 4 and 5 and 2.3–2.7 m on tracks 2 and 3; `extend_platforms`
extends island platform 2/3 by +47 m² along 12 m of kerbs 2 and 3, while 13 of 276 m of kerb 1 lie past the north end of
way 193652542). `av_objects.geojson` by `tools/station3d_av.py fribourg` (Mensuration officielle Canton de Fribourg,
2026-12-13): 5 platform and station canopies (no negative-ID underground levels).

## Neuchâtel (`neuchatel/`)

Made by `tools/station3d_sbb_layers.py neuchatel` (2026-12-10), as for Zürich HB: 44 sector signs (border-style, as at
Lausanne and Genève) and 38 sector centres on tracks 1–7 (0 moved onto their OSM platform by the builder), 11 clocks and
4 ticket machines, all in one SBB section (`Neuchatel`), and `platform_edges.geojson` (a check of OSM's outlines of
platforms 1, 2/3, 4/5 and 6/7, way 32113183 and relations 8209993–8209995: the P 55 kerbs lie 0.05–0.40 m from them,
median, at most 0.9 m on track 7, with 0 m extending past the OSM platform ends). No cadastral survey: Canton Neuchâtel
is not among the verified open-data AV cantons in `tools/station3d_av.py`.

## Lenzburg (`lenzburg/`)

Made by `tools/station3d_sbb_layers.py lenzburg` (2026-12-10), as for Zürich HB: 22 sector signs (`A|A` style) and 22
sector centres on tracks 2–6 (0 moved onto their OSM platform by the builder; SBB lists no sector signs on tracks 1 and
7), 9 clocks and 4 ticket machines, all in one SBB section (`Lenzburg`), and `platform_edges.geojson` (a check of OSM's
outlines of platforms 1, 2/3, 4/5, 6 and 7, ways 165514521, 109073072, 104368289 and relations 5762116–5762117: P 42 on
track 1, P 55 on tracks 2–3, P 30 on tracks 4–6 and P 35 on track 7; tracks 1 and 3–7 lie 0.11–1.01 m median from OSM's
outlines with 0 m beyond their ends, while track 2's 403 BehiG points double back over 746 m for a 374 m edge, 0.38 m
median / 2.9 m max with 7 m beyond). `av_objects.geojson` by `tools/station3d_av.py lenzburg` (Amtliche Vermessung
Kanton Aargau, 2026-12-13): 11 measured underground walls (127 m), 10 floor fills (27 m²) and 5 canopies.

## Vevey (`vevey/`)

Made by `tools/station3d_sbb_layers.py vevey` (2026-12-10), as for Zürich HB: 25 sector signs (border-style, as at
Lausanne and Genève) and 20 sector centres on tracks 1, 2 and 4 (2 moved onto their OSM platform by the builder; letters
run west to east from A to H; no SBB signs on MVR narrow-gauge tracks 5 and 7), 6 clocks and 4 ticket machines, all in
one SBB section (`Vevey`), and `platform_edges.geojson` (a check of OSM's outlines of platforms 1 and 2/4, way 274642392
and relation 9036178: the P 55 kerbs lie 0.15, 0.15 and 0.23 m from them, median, at most 0.7, 0.4 and 0.8 m, with 0 m
extending past the OSM platform ends). No cadastral survey: Canton Vaud does not publish its Amtliche Vermessung openly
on geodienste.ch (WFS access requires cantonal release).

## Schaffhausen (`schaffhausen/`)

Made by `tools/station3d_sbb_layers.py schaffhausen` (2026-12-10), as for Zürich HB: 36 sector signs and 22 sector
centres on tracks 1–6 (0 moved onto their OSM platform by the builder), 14 clocks and 6 ticket machines, and
`platform_edges.geojson` (a check of OSM's outlines of platforms 1, 2/3, 4/5 and 6, ways 116945340 and 172527012 and
relations 13502721 and 13502720: the P 55 kerbs — with short P 30/35 ends — lie 0.07–0.12 m from them, median, at most
0.4 m, with 0 m extending past the OSM platform ends). `av_objects.geojson` by `tools/station3d_av.py schaffhausen`
(Amtliche Vermessung Kanton Schaffhausen, 2026-12-13): 35 measured underground walls (395 m), 29 floor fills (210 m²)
and 8 canopies.

## Brugg AG (`brugg/`)

Made by `tools/station3d_sbb_layers.py brugg` (2026-12-10), as for Zürich HB: 20 sector signs and 20 sector centres on
tracks 1–5 (0 moved onto their OSM platform by the builder), 14 clocks and 4 ticket machines, and
`platform_edges.geojson` (a check of OSM's outlines of platforms 1, 2/3 and 4/5, relations 5746324, 13387616 and
5746326: the P 55 kerbs — with lower P 25/35 ends — lie 0.08–0.20 m from them, median, at most 0.7 m, with 0 m
extending past the OSM platform ends). `av_objects.geojson` by `tools/station3d_av.py brugg` (Amtliche Vermessung Kanton
Aargau, 2026-12-13): 17 measured underground walls (337 m), 13 floor fills (147 m²) and 4 canopies.

## Visp (`visp/`)

Made by `tools/station3d_sbb_layers.py visp` (2026-12-10), as for Zürich HB: 30 sector signs and 15 sector centres on
SBB tracks 4–7 (0 moved onto their OSM platform by the builder; no SBB signs on MGB tracks 1–3), 16 clocks and 2 ticket
machines, and `platform_edges.geojson` (a check of OSM's outlines of MGB platforms 1 and 2/3 and SBB platforms 4/5 and
6/7, way 281369783 and relations 7634648, 7634647 and 7634646: the BehiG kerbs — P 42 on MGB 1–3 and P 55 on SBB 4–7 —
lie 0.05–0.27 m from them, median, at most 0.6 m, with 0 m extending past the OSM platform ends). `av_objects.geojson`
by `tools/station3d_av.py visp` (Mensuration officielle Canton du Valais / Amtliche Vermessung Kanton Wallis,
2026-12-13): 4 platform canopies (no negative-ID underground levels).

## Brig (`brig/`)

Made by `tools/station3d_sbb_layers.py brig` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). No cadastral survey: Canton Valais WFS `ms:SOSF` returned 0 objects for Brig.

## Pfäffikon SZ (`pfaeffikon-sz/`)

Made by `tools/station3d_sbb_layers.py pfaeffikon-sz` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py pfaeffikon-sz` (Amtliche
Vermessung Kanton Schwyz): 8 measured underground walls (68 m), 4 floor fills (44 m²) and 5 canopies.

## Ziegelbrücke (`ziegelbruecke/`)

Made by `tools/station3d_sbb_layers.py ziegelbruecke` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). No cadastral survey: the station lies on the north bank of the Linthkanal in
Schänis (Canton SG), where cantonal AGB restricts redistribution without permission.

## Nyon (`nyon/`)

Made by `tools/station3d_sbb_layers.py nyon` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). No cadastral survey (Canton Vaud requires cantonal release on geodienste.ch).

## Bellinzona (`bellinzona/`)

Made by `tools/station3d_sbb_layers.py bellinzona` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py bellinzona` (Misurazione
ufficiale Cantone Ticino): 11 measured underground walls (109 m), 6 floor fills (55 m²) and 11 canopies.

## Yverdon-les-Bains (`yverdon/`)

Made by `tools/station3d_sbb_layers.py yverdon` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). No cadastral survey (Canton Vaud requires cantonal release on geodienste.ch).

## Solothurn (`solothurn/`)

Made by `tools/station3d_sbb_layers.py solothurn` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py solothurn` (Amtliche Vermessung
Kanton Solothurn): 16 measured underground walls (408 m), 15 floor fills (175 m²) and 14 canopies.

## Montreux (`montreux/`)

Made by `tools/station3d_sbb_layers.py montreux` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). No cadastral survey (Canton Vaud requires cantonal release on geodienste.ch).

## Morges (`morges/`)

Made by `tools/station3d_sbb_layers.py morges` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). No cadastral survey (Canton Vaud requires cantonal release on geodienste.ch).

## Frauenfeld (`frauenfeld/`)

Made by `tools/station3d_sbb_layers.py frauenfeld` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py frauenfeld` (Amtliche
Vermessung Kanton Thurgau): 22 measured underground walls (238 m), 21 floor fills (106 m²) and 3 canopies.

## Wil SG (`wil-sg/`)

Made by `tools/station3d_sbb_layers.py wil-sg` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). No cadastral survey (Canton St. Gallen AGB restricts redistribution without permission).

## Weinfelden (`weinfelden/`)

Made by `tools/station3d_sbb_layers.py weinfelden` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py weinfelden` (Amtliche
Vermessung Kanton Thurgau): 20 measured underground walls (218 m), 14 floor fills (132 m²) and 5 canopies.

## Spiez (`spiez/`)

Made by `tools/station3d_sbb_layers.py spiez` (2026-12-13): BLS/SBB clocks, ticket machines and BehiG platform kerbs
(`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py spiez` (Amtliche Vermessung Kanton Bern): 9
measured walls (308 m), 13 floor fills (151 m²) and 2 canopies.

## Burgdorf (`burgdorf/`)

Made by `tools/station3d_sbb_layers.py burgdorf` (2026-12-13): 19 sector signs and 19 sector centres across all 6 tracks,
10 clocks, 4 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py burgdorf` (Amtliche Vermessung Kanton Bern): 7 measured walls (168 m), 4 floor fills (38 m²) and
7 canopies.

## Interlaken Ost (`interlaken-ost/`)

Made by `tools/station3d_sbb_layers.py interlaken-ost` (2026-12-13): 12 clocks and BehiG platform kerbs
(`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py interlaken-ost` (Amtliche Vermessung Kanton
Bern): 3 measured walls (427 m), 10 floor fills (43 m²) and 6 canopies.

## Sion (`sion/`)

Made by `tools/station3d_sbb_layers.py sion` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). No cadastral survey: Canton Valais WFS `ms:SOSF` returned 0 objects for Sion.

## Sargans (`sargans/`)

Made by `tools/station3d_sbb_layers.py sargans` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). No cadastral survey (Canton St. Gallen AGB restricts redistribution without permission).

## Arth-Goldau (`arth-goldau/`)

Made by `tools/station3d_sbb_layers.py arth-goldau` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py arth-goldau` (Amtliche
Vermessung Kanton Schwyz): 11 measured underground walls (266 m), 15 floor fills (96 m²) and 11 canopies.

## Liestal (`liestal/`)

Made by `tools/station3d_sbb_layers.py liestal` (2026-12-13): 36 sector signs, 25 sector centres on tracks 1–3, 10 clocks,
5 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py liestal` (Amtliche Vermessung Kanton Basel-Landschaft): 23 measured underground walls (318 m), 36
floor fills (181 m²) and 2 canopies.

## Muttenz (`muttenz/`)

Made by `tools/station3d_sbb_layers.py muttenz` (2026-12-13): 16 sector signs, 13 sector centres on tracks 1–4, 5 clocks,
1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py muttenz` (Amtliche Vermessung Kanton Basel-Landschaft): 5 measured underground walls (37 m), 5
floor fills (15 m²) and 2 canopies.

## Pratteln (`pratteln/`)

Made by `tools/station3d_sbb_layers.py pratteln` (2026-12-13): 5 clocks, 2 ticket machines and BehiG platform kerbs
(`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py pratteln` (Amtliche Vermessung Kanton
Basel-Landschaft): 3 measured underground walls (91 m), 1 floor fill (28 m²) and 6 canopies.

## Rotkreuz (`rotkreuz/`)

Made by `tools/station3d_sbb_layers.py rotkreuz` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py rotkreuz` (Amtliche Vermessung
Kanton Zug): 16 measured underground walls (258 m), 14 floor fills (109 m²) and 14 canopies.

## Baar (`baar/`)

Made by `tools/station3d_sbb_layers.py baar` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py baar` (Amtliche Vermessung Kanton Zug):
8 measured underground walls (123 m), 5 floor fills (100 m²), 10 pillars and 7 canopies.

## Sursee (`sursee/`)

Made by `tools/station3d_sbb_layers.py sursee` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). No cadastral survey (Canton Luzern requires cantonal release on geodienste.ch).

## Romanshorn (`romanshorn/`)

Made by `tools/station3d_sbb_layers.py romanshorn` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py romanshorn` (Amtliche
Vermessung Kanton Thurgau): 6 measured underground walls (44 m), 5 floor fills (10 m²) and 1 canopy.

## Kreuzlingen (`kreuzlingen/`)

Made by `tools/station3d_sbb_layers.py kreuzlingen` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py kreuzlingen` (Amtliche
Vermessung Kanton Thurgau): 8 measured underground walls (89 m), 9 floor fills (36 m²) and 5 canopies.

## Rorschach (`rorschach/`)

Made by `tools/station3d_sbb_layers.py rorschach` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). No cadastral survey (Canton St. Gallen AGB restricts redistribution without
permission).

## Zofingen (`zofingen/`)

Made by `tools/station3d_sbb_layers.py zofingen` (2026-12-13): 19 sector signs, 18 sector centres on tracks 1–3, 5 clocks
and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py zofingen` (Amtliche
Vermessung Kanton Aargau): 18 measured underground walls (399 m), 13 floor fills (112 m²) and 4 canopies.

## Langenthal (`langenthal/`)

Made by `tools/station3d_sbb_layers.py langenthal` (2026-12-13): 16 sector signs, 13 sector centres on tracks 2, 3 and 14,
9 clocks, 3 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py langenthal` (Amtliche Vermessung Kanton Bern): 16 measured underground walls (245 m), 16 floor
fills (94 m²) and 3 canopies.

## Wettingen (`wettingen/`)

Made by `tools/station3d_sbb_layers.py wettingen` (2026-12-13): 9 sector signs, 9 sector centres on tracks 3–5, 5 clocks,
2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py wettingen` (Amtliche Vermessung Kanton Aargau): 12 measured underground walls (183 m), 9 floor
fills (65 m²) and 1 canopy.

## Locarno (`locarno/`)

Made by `tools/station3d_sbb_layers.py locarno` (2026-12-13): 13 sector signs, 10 sector centres, 8 clocks, 4 ticket
machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py locarno`
(Misurazione ufficiale Cantone Ticino): 5 measured underground walls (80 m), 9 floor fills (73 m²) and 4 canopies.

## Mendrisio (`mendrisio/`)

Made by `tools/station3d_sbb_layers.py mendrisio` (2026-12-13): 20 sector signs, 20 sector centres, 5 clocks, 5 ticket
machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py mendrisio`
(Misurazione ufficiale Cantone Ticino): 9 measured underground walls (209 m), 9 floor fills (32 m²), 21 pillars and 8
canopies.

## Chiasso (`chiasso/`)

Made by `tools/station3d_sbb_layers.py chiasso` (2026-12-13): 28 sector signs, 25 sector centres, 7 clocks, 3 ticket
machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py chiasso`
(Misurazione ufficiale Cantone Ticino): 4 canopies.

## Martigny (`martigny/`)

Made by `tools/station3d_sbb_layers.py martigny` (2026-12-13): 30 sector signs, 27 sector centres on tracks 1–3 and 50,
6 clocks, 4 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py martigny` (Mensuration officielle Canton du Valais): 5 measured underground walls (147 m), 4 floor
fills (10 m²) and 4 canopies.

## Sierre/Siders (`sierre/`)

Made by `tools/station3d_sbb_layers.py sierre` (2026-12-13): 18 sector signs, 10 sector centres on tracks 1–3, 4 clocks,
2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py sierre` (Mensuration officielle Canton du Valais): 11 measured underground walls (205 m), 10 floor
fills (110 m²), 2 pillars and 2 canopies.

## Aigle (`aigle/`)

Made by `tools/station3d_sbb_layers.py aigle` (2026-12-13): 18 sector signs, 10 sector centres on tracks 1–3, 4 clocks,
2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). No cadastral survey (Canton Vaud requires cantonal
release on geodienste.ch).

## Landquart (`landquart/`)

Made by `tools/station3d_sbb_layers.py landquart` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). No cadastral survey (Canton Graubünden does not publish under opendata.swiss
free-use terms on geodienste.ch).

## Buchs SG (`buchs-sg/`)

Made by `tools/station3d_sbb_layers.py buchs-sg` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). No cadastral survey (Canton St. Gallen AGB restricts redistribution without
permission).

## Gossau SG (`gossau-sg/`)

Made by `tools/station3d_sbb_layers.py gossau-sg` (2026-12-13): SBB sector signs, clocks, ticket machines and BehiG
platform kerbs (`platform_edges.geojson`). No cadastral survey (Canton St. Gallen AGB restricts redistribution without
permission).

## La Chaux-de-Fonds (`la-chaux-de-fonds/`)

Made by `tools/station3d_sbb_layers.py la-chaux-de-fonds` (2026-12-13): 22 sector signs, 18 sector centres, 2 clocks,
3 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). No cadastral survey (Canton Neuchâtel requires
cantonal release on geodienste.ch).

## Delémont (`delemont/`)

Made by `tools/station3d_sbb_layers.py delemont` (2026-12-13): 18 sector signs, 16 sector centres, 8 clocks, 3 ticket
machines and BehiG platform kerbs (`platform_edges.geojson`). No cadastral survey (Canton Jura requires cantonal release
on geodienste.ch).

## Emmenbrücke (`emmenbruecke/`)

Made by `tools/station3d_sbb_layers.py emmenbruecke` (2026-12-13): 10 sector signs, 7 sector centres, 3 clocks, 1 ticket
machine and BehiG platform kerbs (`platform_edges.geojson`). No cadastral survey (Canton Luzern requires cantonal
release on geodienste.ch).

## Basel Bad Bf (`basel-bad/`)

Made by `tools/station3d_sbb_layers.py basel-bad` (2026-12-13): DB-operated station (0 SBB sector signs, clocks, ticket
machines or BehiG kerbs). `av_objects.geojson` by `tools/station3d_av.py basel-bad` (Amtliche Vermessung Kanton
Basel-Stadt): 11 measured underground walls (75 m), 13 floor fills (50 m²), 4 pillars and 25 canopies.

## Rheinfelden (`rheinfelden/`)

Made by `tools/station3d_sbb_layers.py rheinfelden` (2026-12-13): 8 sector signs, 6 sector centres on tracks 3–4, 6
clocks, 2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py rheinfelden` (Amtliche Vermessung Kanton Aargau): 11 measured underground walls (89 m), 6 floor
fills (25 m²) and 1 canopy.

## Dornach-Arlesheim (`dornach-arlesheim/`)

Made by `tools/station3d_sbb_layers.py dornach-arlesheim` (2026-12-13): 5 clocks, 3 ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py dornach-arlesheim` (Amtliche Vermessung
Kanton Solothurn / Basel-Landschaft): 7 measured underground walls (71 m), 2 floor fills (23 m²) and 4 canopies.

## Lancy-Pont-Rouge (`lancy-pont-rouge/`)

Made by `tools/station3d_sbb_layers.py lancy-pont-rouge` (2026-12-13): 12 sector signs, 10 sector centres on tracks 1–2,
5 clocks, 2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py lancy-pont-rouge` (Mensuration officielle Canton de Genève): 2 pillars and 14 canopies.

## Grenchen Süd (`grenchen-sued/`)

Made by `tools/station3d_sbb_layers.py grenchen-sued` (2026-12-13): 9 sector signs, 9 sector centres on tracks 1–3, 4
clocks, 2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py grenchen-sued` (Amtliche Vermessung Kanton Solothurn): 4 measured underground walls (58 m), 2
floor fills (5 m²) and 6 canopies.

## Grenchen Nord (`grenchen-nord/`)

Made by `tools/station3d_sbb_layers.py grenchen-nord` (2026-12-13): 3 clocks, 1 ticket machine and BehiG platform kerbs
(`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py grenchen-nord` (Amtliche Vermessung Kanton
Solothurn): 6 measured underground walls (124 m), 1 floor fill (13 m²) and 3 canopies.

## Lyss (`lyss/`)

Made by `tools/station3d_sbb_layers.py lyss` (2026-12-13): 24 sector signs, 21 sector centres on tracks 1–5, 4 clocks,
3 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py
lyss` (Amtliche Vermessung Kanton Bern): 7 measured underground walls (128 m), 7 floor fills (36 m²) and 3 canopies.

## Interlaken West (`interlaken-west/`)

Made by `tools/station3d_sbb_layers.py interlaken-west` (2026-12-13): 6 clocks, 4 ticket machines and BehiG platform
kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py interlaken-west` (Amtliche Vermessung
Kanton Bern): 10 measured underground walls (132 m), 8 floor fills (67 m²) and 6 canopies.

## Lauterbrunnen (`lauterbrunnen/`)

Made by `tools/station3d_sbb_layers.py lauterbrunnen` (2026-12-13): BOB/WAB private station (0 SBB sector signs, clocks,
ticket machines or BehiG kerbs). `av_objects.geojson` by `tools/station3d_av.py lauterbrunnen` (Amtliche Vermessung
Kanton Bern): 16 measured underground walls (86 m), 11 floor fills (70 m²) and 1 canopy.

## Ostermundigen (`ostermundigen/`)

Made by `tools/station3d_sbb_layers.py ostermundigen` (2026-12-13): BehiG platform kerbs (`platform_edges.geojson`).
`av_objects.geojson` by `tools/station3d_av.py ostermundigen` (Amtliche Vermessung Kanton Bern): 10 measured underground
walls (176 m), 9 floor fills (35 m²) and 2 canopies.

## Wohlen AG (`wohlen-ag/`)

Made by `tools/station3d_sbb_layers.py wohlen-ag` (2026-12-13): 11 sector signs, 10 sector centres on tracks 2–3, 6
clocks, 3 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py wohlen-ag` (Amtliche Vermessung Kanton Aargau): 7 measured underground walls (102 m), 8 floor
fills (38 m²) and 6 canopies.

## Turgi (`turgi/`)

Made by `tools/station3d_sbb_layers.py turgi` (2026-12-13): 11 sector signs, 9 sector centres on tracks 2–4, 7 clocks,
3 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py
turgi` (Amtliche Vermessung Kanton Aargau): 10 measured underground walls (214 m), 12 floor fills (72 m²) and 3 canopies.

## Basel Dreispitz (`basel-dreispitz/`)

Made by `tools/station3d_sbb_layers.py basel-dreispitz` (2026-12-13): 2 clocks, 1 ticket machine and BehiG platform kerbs
(`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py basel-dreispitz` (Amtliche Vermessung Kanton
Basel-Stadt / Basel-Landschaft): 3 pillars and 2 canopies.

## Altdorf UR (`altdorf-ur/`)

Made by `tools/station3d_sbb_layers.py altdorf-ur` (2026-12-13): 16 sector signs, 15 sector centres on tracks 1 and 4,
5 clocks, 3 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py altdorf-ur` (Amtliche Vermessung Kanton Uri): 5 measured underground walls (98 m), 6 floor fills
(23 m²), 3 pillars and 3 canopies.

## Schwyz (`schwyz/`)

Made by `tools/station3d_sbb_layers.py schwyz` (2026-12-13): 18 sector signs, 16 sector centres on tracks 2–3, 7 clocks,
2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py
schwyz` (Amtliche Vermessung Kanton Schwyz): 7 measured underground walls (126 m), 3 floor fills (18 m²) and 2 canopies.

## Cham (`cham/`)

Made by `tools/station3d_sbb_layers.py cham` (2026-12-13): 4 clocks, 1 ticket machine and BehiG platform kerbs
(`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py cham` (Amtliche Vermessung Kanton Zug): 9
measured underground walls (70 m), 5 floor fills (21 m²) and 4 canopies.

## Glarus (`glarus/`)

Made by `tools/station3d_sbb_layers.py glarus` (2026-12-13): 4 clocks, 1 ticket machine and BehiG platform kerbs
(`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py glarus` (Amtliche Vermessung Kanton Glarus):
7 measured underground walls (44 m), 3 floor fills (32 m²) and 2 canopies.

## Lachen SZ (`lachen-sz/`)

Made by `tools/station3d_sbb_layers.py lachen-sz` (2026-12-13): 8 sector signs, 6 sector centres on tracks 2–3, 4 clocks,
1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py
lachen-sz` (Amtliche Vermessung Kanton Schwyz): 15 measured underground walls (127 m), 9 floor fills (58 m²) and 3
canopies.

## Sissach (`sissach/`)

Made by `tools/station3d_sbb_layers.py sissach` (2026-12-13): 8 sector signs, 8 sector centres on tracks 1 and 3, 4
clocks, 2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py sissach` (Amtliche Vermessung Kanton Basel-Landschaft): 3 measured underground walls (29 m), 4
floor fills (38 m²) and 4 canopies.

## Laufen (`laufen/`)

Made by `tools/station3d_sbb_layers.py laufen` (2026-12-13): 9 sector signs, 8 sector centres on track 2, 4 clocks, 1
ticket machine and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py
laufen` (Amtliche Vermessung Kanton Basel-Landschaft): 6 measured underground walls (154 m), 5 floor fills (21 m²) and 2
canopies.

## Möhlin (`moehlin/`)

Made by `tools/station3d_sbb_layers.py moehlin` (2026-12-13): 12 sector signs, 12 sector centres on tracks 2–3, 5 clocks,
1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py
moehlin` (Amtliche Vermessung Kanton Aargau): 6 measured underground walls (93 m), 6 floor fills (26 m²) and 2 canopies.

## Münsingen (`muensingen/`)

Made by `tools/station3d_sbb_layers.py muensingen` (2026-12-13): 9 sector signs, 9 sector centres on tracks 1–3, 5 clocks,
1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py
muensingen` (Amtliche Vermessung Kanton Bern): 8 measured underground walls (111 m), 5 floor fills (12 m²) and 4 canopies.

## Herzogenbuchsee (`herzogenbuchsee/`)

Made by `tools/station3d_sbb_layers.py herzogenbuchsee` (2026-12-13): 14 sector signs, 12 sector centres on tracks 1–2,
5 clocks, 2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py herzogenbuchsee` (Amtliche Vermessung Kanton Bern): 3 measured underground walls (7 m), 2 floor
fills (5 m²) and 4 canopies.

## Aarburg-Oftringen (`aarburg-oftringen/`)

Made by `tools/station3d_sbb_layers.py aarburg-oftringen` (2026-12-13): 14 sector signs, 11 sector centres on tracks
1–3, 5 clocks, 1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py aarburg-oftringen` (Amtliche Vermessung Kanton Aargau): 3 measured underground walls (9 m), 2
floor fills (9 m²) and 2 canopies.

## Erstfeld (`erstfeld/`)

Made by `tools/station3d_sbb_layers.py erstfeld` (2026-12-13): 7 clocks, 1 ticket machine and BehiG platform kerbs on
tracks 1, 2 and 4 (`platform_edges.geojson`; SBB `sektortafel` omits `kundengleisnummer` here). `av_objects.geojson` by
`tools/station3d_av.py erstfeld` (Amtliche Vermessung Kanton Uri): 2 measured underground walls (34 m) and 3 floor fills
(8 m²).

## Göschenen (`goeschenen/`)

Made by `tools/station3d_sbb_layers.py goeschenen` (2026-12-13): 13 sector signs, 12 sector centres on tracks 1–3, 5
clocks, 1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py goeschenen` (Amtliche Vermessung Kanton Uri): 7 measured underground walls (87 m), 5 floor fills
(35 m²) and 1 canopy.

## Andermatt (`andermatt/`)

Made by `tools/station3d_sbb_layers.py andermatt` (2026-12-13): MGB private station (0 SBB sector signs, clocks, ticket
machines or BehiG kerbs). `av_objects.geojson` by `tools/station3d_av.py andermatt` (Amtliche Vermessung Kanton Uri): 4
measured underground walls (126 m), 5 floor fills (74 m²) and 2 canopies.

## Giubiasco (`giubiasco/`)

Made by `tools/station3d_sbb_layers.py giubiasco` (2026-12-13): 30 sector signs, 26 sector centres on tracks 1–5, 6
clocks, 1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). Canton TI AV returned 0 features within the
station extent.

## Biasca (`biasca/`)

Made by `tools/station3d_sbb_layers.py biasca` (2026-12-13): 18 sector signs, 16 sector centres on tracks 2–3, 4 clocks,
3 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py
biasca` (Amtliche Vermessung Kanton Tessin): 15 live objects (0 walls/canopies intersecting walkable floors).

## Appenzell (`appenzell/`)

Made by `tools/station3d_sbb_layers.py appenzell` (2026-12-13): Appenzeller Bahnen private station (0 SBB open-data
layers). `av_objects.geojson` by `tools/station3d_av.py appenzell` (Amtliche Vermessung Kanton Appenzell Innerrhoden): 6
measured underground walls (67 m), 5 floor fills (27 m²) and 1 canopy.

## Wildegg (`wildegg/`)

Made by `tools/station3d_sbb_layers.py wildegg` (2026-12-13): 10 sector signs, 8 sector centres on tracks 1–2, 4 clocks,
2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py
wildegg` (Amtliche Vermessung Kanton Aargau): 3 measured underground walls (58 m), 2 floor fills (38 m²) and 1 canopy.

## Konolfingen (`konolfingen/`)

Made by `tools/station3d_sbb_layers.py konolfingen` (2026-12-13): 25 sector signs, 21 sector centres on tracks 2–6, 7
clocks, 2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py konolfingen` (Amtliche Vermessung Kanton Bern): 6 measured underground walls (56 m), 7 floor
fills (31 m²) and 5 canopies.

## Frutigen (`frutigen/`)

Made by `tools/station3d_sbb_layers.py frutigen` (2026-12-13): 5 placed clocks, 1 ticket machine and BehiG platform
kerbs on tracks 1–3 (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py frutigen` (Amtliche
Vermessung Kanton Bern): 4 measured underground walls (142 m), 4 floor fills (41 m²) and 1 canopy.

## Zweisimmen (`zweisimmen/`)

Made by `tools/station3d_sbb_layers.py zweisimmen` (2026-12-13): 5 clocks, 1 ticket machine and BehiG platform kerbs on
tracks 3–8 and 12 (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py zweisimmen` (Amtliche
Vermessung Kanton Bern): 2 measured underground walls (128 m), 2 floor fills (88 m²) and 1 canopy.

## Belp (`belp/`)

Made by `tools/station3d_sbb_layers.py belp` (2026-12-13): 5 clocks, 3 ticket machines and BehiG platform kerbs on
tracks 1–3 (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py belp` (Amtliche Vermessung Kanton
Bern): 9 measured underground walls (137 m), 10 floor fills (30 m²) and 1 canopy.

## Amriswil (`amriswil/`)

Made by `tools/station3d_sbb_layers.py amriswil` (2026-12-13): 12 sector signs, 8 sector centres on tracks 1–2, 7
clocks, 1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py amriswil` (Amtliche Vermessung Kanton Thurgau): 5 measured underground walls (48 m), 2 floor fills
(7 m²) and 2 canopies.

## Arbon (`arbon/`)

Made by `tools/station3d_sbb_layers.py arbon` (2026-12-13): 2 clocks, 1 ticket machine and BehiG platform kerb on track
1 (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py arbon` (Amtliche Vermessung Kanton
Thurgau): 10 measured underground walls (119 m) and 3 floor fills (51 m²).

## Gelterkinden (`gelterkinden/`)

Made by `tools/station3d_sbb_layers.py gelterkinden` (2026-12-13): 13 sector signs, 12 sector centres on tracks 2–4, 3
clocks, 1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` and
`platform_outlines.geojson` by `tools/station3d_av.py gelterkinden` (Amtliche Vermessung Kanton Basel-Landschaft): 3
measured underground walls (63 m), 3 floor fills (13 m²), 1 canopy and surveyed `Bahnsteig` outline for platform 2.

## Payerne (`payerne/`)

Made by `tools/station3d_sbb_layers.py payerne` (2026-12-13): 6 clocks, 1 ticket machine and BehiG platform kerbs on
tracks 1–5 (`platform_edges.geojson`). No cadastral survey (Canton VD requires cantonal release).

## Palézieux (`palezieux/`)

Made by `tools/station3d_sbb_layers.py palezieux` (2026-12-13): 3 clocks, 2 ticket machines and BehiG platform kerbs on
tracks 1–3 and 11 (`platform_edges.geojson`). No cadastral survey (Canton VD requires cantonal release).

## Davos Platz (`davos-platz/`)

RhB private station (0 SBB open-data layers). No cadastral survey (Canton GR does not publish under opendata.swiss free
terms).

## St. Gallen St. Fiden (`st-gallen-st-fiden/`)

Made by `tools/station3d_sbb_layers.py st-gallen-st-fiden` (2026-12-13): 12 sector signs, 9 sector centres on tracks 1,
3 and 4, 4 clocks, 1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). No cadastral survey (Canton SG
AGB restricts redistribution).

## St. Moritz (`st-moritz/`)

RhB private station (0 SBB open-data layers). No cadastral survey (Canton GR does not publish under opendata.swiss free
terms).

## Wattwil (`wattwil/`)

Made by `tools/station3d_sbb_layers.py wattwil` (2026-12-13): SOB station (0 SBB sector signs, clocks or ticket
machines) with BehiG platform kerbs on tracks 1–5 (`platform_edges.geojson`). No cadastral survey (Canton SG AGB
restricts redistribution).

## Uznach (`uznach/`)

Made by `tools/station3d_sbb_layers.py uznach` (2026-12-13): 22 sector signs, 18 sector centres on tracks 1–4, 9 clocks,
1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). No cadastral survey (Canton SG AGB restricts
redistribution).

## St. Margrethen SG (`st-margrethen/`)

Made by `tools/station3d_sbb_layers.py st-margrethen` (2026-12-13): 23 sector signs, 11 sector centres on tracks 1–3, 7
clocks, 2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). No cadastral survey (Canton SG AGB
restricts redistribution).

## Stein am Rhein (`stein-am-rhein/`)

Made by `tools/station3d_sbb_layers.py stein-am-rhein` (2026-12-13): 5 clocks, 1 ticket machine and BehiG platform kerbs
on tracks 1–3 (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py stein-am-rhein` (Amtliche
Vermessung Kanton Schaffhausen): 5 measured underground walls (19 m), 5 floor fills (18 m²) and 1 canopy.

## Frick (`frick/`)

Made by `tools/station3d_sbb_layers.py frick` (2026-12-13): 15 sector signs, 11 sector centres on tracks 1–3, 7 clocks,
1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py
frick` (Amtliche Vermessung Kanton Aargau): 3 measured underground walls (35 m), 2 floor fills (8 m²) and 1 canopy.

## Muri AG (`muri-ag/`)

Made by `tools/station3d_sbb_layers.py muri-ag` (2026-12-13): 12 sector signs, 10 sector centres on tracks 3–4, 2 clocks,
1 ticket machine and BehiG platform kerbs on tracks 1, 3 and 4 (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py muri-ag` (Amtliche Vermessung Kanton Aargau): 4 measured underground walls (72 m), 3 floor fills
(18 m²) and 1 canopy.

## Oensingen (`oensingen/`)

Made by `tools/station3d_sbb_layers.py oensingen` (2026-12-13): 10 sector signs, 8 sector centres on tracks 3–4, 3
clocks, 1 ticket machine and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py oensingen` (Amtliche Vermessung Kanton Solothurn): 3 measured underground walls (67 m), 3 floor
fills (10 m²) and 3 canopies.

## Worblaufen (`worblaufen/`)

RBS private station (0 SBB open-data layers). `av_objects.geojson` by `tools/station3d_av.py worblaufen` (Amtliche
Vermessung Kanton Bern): 12 measured underground walls (208 m), 19 floor fills (113 m²) and 8 canopies.

## Niederbipp (`niederbipp/`)

Made by `tools/station3d_sbb_layers.py niederbipp` (2026-12-13): 3 clocks, 2 ticket machines and BehiG platform kerbs on
tracks 3–4 (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py niederbipp` (Amtliche Vermessung
Kanton Bern): 1 measured underground wall (57 m), 1 floor fill (1 m²) and 1 canopy.

## Romont FR (`romont/`)

Made by `tools/station3d_sbb_layers.py romont` (2026-12-13): 19 sector signs, 11 sector centres on tracks 1–4, 5 clocks,
2 ticket machines and BehiG platform kerbs on tracks 1–4 and 6 (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py romont` (Mensuration officielle Canton de Fribourg): 3 measured underground walls (60 m), 2 floor
fills (25 m²) and 3 canopies.

## Stein-Säckingen (`stein-saeckingen/`)

Made by `tools/station3d_sbb_layers.py stein-saeckingen` (2026-12-13): 12 sector signs, 12 sector centres on tracks 2–5,
7 clocks, 2 ticket machines and BehiG platform kerbs (`platform_edges.geojson`). `av_objects.geojson` by
`tools/station3d_av.py stein-saeckingen` (Amtliche Vermessung Kanton Aargau): 3 measured underground walls (123 m), 2
floor fills (25 m²) and 2 canopies.

## St-Maurice (`st-maurice/`)

Made by `tools/station3d_sbb_layers.py st-maurice` (2026-12-13): 19 sector signs, 12 sector centres on tracks 1–3, 4
clocks, 1 ticket machine and BehiG platform kerbs on tracks 1–4 and 6 (`platform_edges.geojson`). `av_objects.geojson`
by `tools/station3d_av.py st-maurice` (Mensuration officielle Canton du Valais): 1 measured underground wall (12 m), 1
floor fill (13 m²) and 2 canopies.

## Ins (`ins/`)

Made by `tools/station3d_sbb_layers.py ins` (2026-12-13): 5 clocks, 1 BLS ticket machine and BehiG platform kerbs on
tracks 3–4 (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py ins` (Amtliche Vermessung Kanton
Bern): 7 measured underground walls (66 m), 2 floor fills (11 m²) and 5 canopies.

## Kerzers (`kerzers/`)

Made by `tools/station3d_sbb_layers.py kerzers` (2026-12-13): 5 placed clocks, 1 BLS ticket machine and BehiG platform
kerbs on tracks 1, 3, 4 and 6 (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py kerzers`
(Mensuration officielle Canton de Fribourg): 14 measured underground walls (134 m), 7 floor fills (50 m²) and 5 canopies.

## Murten/Morat (`murten/`)

Made by `tools/station3d_sbb_layers.py murten` (2026-12-13): 4 clocks, 2 BLS ticket machines and BehiG platform kerbs on
tracks 1–4 (`platform_edges.geojson`). `av_objects.geojson` by `tools/station3d_av.py murten` (Mensuration officielle
Canton de Fribourg): 2 canopies.
