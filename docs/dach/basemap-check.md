# Base map outside Switzerland: measured check (14 Dec 2026)

All numbers come from real requests made today (`curl/8` UA, no other identifying headers), decoded with `@mapbox/vector-tile` + `pbf` in a scratch folder. About 60 tiles in total. Tile coordinates are XYZ.

## 1. How far swisstopo's base map reaches

TileJSON `ch.swisstopo.base.vt/v1.0.0/tiles.json`: bounds `[3.57, 44.18, 13.66, 48.88]`, z0–14, 27 layers (including `transportation`, `building`, `poi`, `place`, `housenumber`). The relief TileJSON has the same bounds. **The bounds are a rectangle, and the data inside it stops at the Swiss border.**

| Place | z10 tile: status, raw bytes, layers | z14 tile: status, raw bytes, layers |
|---|---|---|
| Bern | 200, 730 kB, transportation 24 877, place 53 | 200, 489 kB (223 kB gz), building 4858, poi 406, transportation 1809, housenumber 2886 |
| Basel/Lörrach (14/8540/5721 = Lörrach) | 200, 233 kB; roads reach lat ≤ 47.601 (border ≈ 47.59) | **200, 253 B: `administrative_unit` only** |
| Konstanz (14/8609/5718) | 200, 269 kB; roads reach lat ≤ 47.666 | 200, 133 kB, building 906, but every feature has lat ≤ 47.661: Kreuzlingen only, cut at the border |
| Bregenz | 200, 266 kB; roads reach lon ≤ 9.673 (the Rhine) | 200, 2.5 kB: lake, 1 road |
| Freiburg, Stuttgart, München | 200, 253 B, `administrative_unit` only | the same |
| Berlin, Wien (outside the bounds) | 404 | 404 |

At z6–8 (7/68/44, 6/34/22, 8/135/89) there is also nothing beyond the border. `place` labels exist only inside Switzerland (the z10 tile at Konstanz names only Kreuzlingen, Bottighofen, …). **Full detail ends at the national border at every zoom. Even at z6 there is no context outside Switzerland, and the 200-but-empty tiles inside the rectangle still cost a request each.**

## 2. Candidates at z14, and what the app reads

Fetched tiles: OpenFreeMap (`/planet` TileJSON → `planet/20261122_124456_pt/{z}/{x}/{y}.pbf`, global, z0–14) at Berlin, München, Wien, Innsbruck and Bern. basemap.de (`bm_web_de_3857.json`, bounds `[5.8,47.2,15.1,55.1]`, z0–15) at Berlin and München (Wien: 404). basemap.at (Esri VTS, `tile/{z}/{y}/{x}`, 512 px levels = XYZ zooms, to z16) at Wien and Innsbruck (München: 404).

- **OpenFreeMap** (OpenMapTiles schema) has the same layer names as swisstopo, which is OMT-derived. The decoded Wien tile has transportation 1191, building 143 (merged), poi 7947 and transportation_name 409.
- **basemap.de** uses German AAA-style layers such as `Verkehrslinie` (`klasse` = "Gemeindestraße", "Straßenbahn", "U-Bahn", "Eisenbahn"…, `bauwerk` = "Tunnel, Unterführung"/"Brücke", `ebene`), `Gebaeudeflaeche` (`hoehe` in coarse steps 3/6/9/12/15) and `Verkehrspunkt` (`klasse` Bahnhof/U-Bahn-Hs…, `name`, `kennung`).
- **basemap.at** draws a cartographic product: features are merged by symbol, so the Wien tile has only **7** road features, and the only attribute is `_symbol`. It has no classes, tunnels or heights, and no railway layer apart from `GIP_L_Ubahn`/`BHF_*`.

Every place in the code that reads a base-map layer or property:

| Needed thing (where) | swisstopo | OpenFreeMap | basemap.de | basemap.at |
|---|---|---|---|---|
| `transportation` + `class` ∈ ROAD_HALF/rail/transit (`live-lines.ts:21-26`, `vector-lines.ts:88`, `lines-worker.ts:55`, `live-vehicles.ts:81,175`) | yes | **same**: motorway…tertiary, minor, service, busway, track, path, rail, transit. `footway` is `class=path, subclass=footway` (path is already in ROAD_HALF) | equivalent: `Verkehrslinie.klasse`, needs a mapping table | nothing usable |
| `brunnel` = tunnel/bridge (`vector-lines.ts:88`, `journey-map.ts:201`, `xray.ts:127-131`) | yes | **same** | `bauwerk` = "Tunnel, Unterführung"/"Brücke" | separate layers (`…TUNNEL…`, `…BRÜCKE`), no attributes |
| `oneway` = 1 (`vector-lines.ts:88`) | yes | **same** (1/-1) | `fahrbahn`? not equivalent | no |
| `layer` (style only) | yes | **same** | `ebene` | no |
| `subclass` tram/funicular… (style) | yes | **same** (tram, subway, narrow_gauge, funicular) | in `klasse` | no |
| `xray.ts:106` / `station-ghost.ts:190` pick "the first layer whose source-layer is transportation / building" | one source | same names, so the code would pick **the wrong source** and must be made source-aware | other names | other names |
| `building` + `render_height`, `render_min_height` (`station-ghost.ts:210-222`, `onboarding.ts:247-252`) | yes | **same** (metres; plus `hide_3d`, `colour`) | `Gebaeudeflaeche.hoehe` (3 m steps) | no (`GEBAEUDE_F_AGG`, `_symbol` 0/1) |
| `building.class = roof` (`station-ghost.ts:223`) | yes | no (roofs not separate) | `lage` (above/below ground) | no |
| `poi` + `station_id` (Swiss UIC) (`platforms.ts:615-622`) | yes, 85xxxxx | **`poi` exists but has no id**: `class=railway`, `subclass` station/halt/tram_stop/subway, `bus/bus_stop`, `name`/`name_de` | `Verkehrspunkt` name + `kennung` (not UIC/IFOPT) | `BHF_L13-20._name` only |
| z14 as the tile zoom for lines (`live-vehicles.ts:81`) | z14 max | z14 max | z15 max | z16 |

## 3. Fonts and sprites

The app's own symbol layers use `Frutiger Neue Bold` (`platforms.ts:218`) and `Frutiger Neue Regular` (`hiking/index.ts:143`, `mtb/index.ts:168`, `ski/index.ts:259`, `places/index.ts:46`). swisstopo's style uses Frutiger Neue Regular/Italic/Condensed *. OpenFreeMap Liberty uses Noto Sans Regular/Bold/Italic, basemap.de uses Roboto and Noto Sans, and basemap.at uses Corbel and Arial.

Glyph requests:

| Glyph request | Status |
|---|---|
| swisstopo `Frutiger Neue Regular` 0-255 | 75.6 kB |
| swisstopo `Frutiger Neue Regular` 256-511 | 63 kB |
| swisstopo `Frutiger Neue Regular` 1024-1279 (Cyrillic) | 43 B (empty) |
| swisstopo `Noto Sans Regular` | 404 |
| OpenFreeMap `Frutiger Neue Bold` | 404 |

MapLibre 6.19.0 (style-spec ^26.8; checked in style-spec 27.4 `latest.json`):

- **`glyphs` is one URL template per style.** `font-faces` exists, but only for local font files used for complex scripts.
- **`sprite` can be an array `[{id, url}]`.** Images are then referenced as `id:image`, and `id: 'default'` keeps unprefixed names, so swisstopo stays `default` and OpenFreeMap becomes `ofm:`. `tilejson.ts:styleFiles` already handles a sprite array.

The composite should therefore keep swisstopo's glyph URL. Every OpenFreeMap symbol layer's `text-font` becomes the Frutiger Neue equivalent (Regular, Bold or Italic), and every `icon-image` gets the `ofm:` prefix. German names (ä ö ü ß) are in range 0-255, so no new glyph range is needed. The app's own symbol layers need no change to render outside Switzerland.

## 4. The composite in one style

MapLibre's doc for vector `bounds` says: "no tiles outside of the given bounds are requested". Bounds are a tile-level rectangle test, so they cannot cut out Switzerland.

| Option | Requests | Seam / overlap | Verdict |
|---|---|---|---|
| Source `bounds` alone | OFM fetched everywhere in Switzerland (Bern z14: 303 kB gz extra per tile); swisstopo's empty 253 B tiles across south Germany | both draw in Switzerland | not enough |
| Layer filters (`within`) | no saving | `within` evaluates only Points and LineStrings, not polygons, and a line crossing the border is all or nothing | only for labels |
| **Mask fill** (Swiss polygon, swisstopo background colour) between the OFM layers (below) and the swisstopo layers (above) | no saving by itself | clean: swisstopo's data ends at the border, and the mask hides OFM inside. One background layer, so land is continuous | **yes** |
| **`addProtocol`** answering out-of-area tiles with an empty `ArrayBuffer` | OFM: none inside Switzerland. swisstopo: none outside. Only tiles crossing the border fetch both | n/a | **yes, with the mask** |
| `setStyle` (diff) by map centre | one source at a time | at the border one side is blank. Switching restyles every layer (≈100 + 66), reloads sources, and the app's own layers are re-added (`map-view.ts:107-111`) | no |

Under the recommended design, the border looks like this:

- Outside Switzerland, OFM fills the map up to the mask's edge. Inside, swisstopo draws on top.
- Roads crossing the border are drawn by OFM up to the mask and by swisstopo from the border. If the mask is buffered about 30 m inward, the two overlap slightly instead of leaving a gap.
- Labels use `["!", ["within", CH]]` on OFM symbol layers, so hidden OFM labels inside Switzerland don't take collision space. swisstopo's layers sit higher and are placed first.
- Lakes on the border (Bodensee, Léman) may get two names. The lake fill has two different blues, with a seam on the line where the mask polygon cuts the lake.
- The dark theme runs `makeDarkStyle` over the composite. The mask must be remapped like the background. OFM's layer ids (`road_*`, `road_*_casing`, `bridge_*`) don't match the regexes at `map-style.ts:88-89`, so OFM roads would get `darkGround`. The theme needs an extra id rule for Liberty's ids.
- The service worker (`sw.ts:110-121`) caches only `vectortiles*.geo.admin.ch`. `tiles.openfreemap.org/planet/<version>/…` and `/fonts`, `/sprites` need rules. The URL changes weekly, so a cached entry under an older version stays valid for its own URL; use a capped cache.

## 5. Terms, CORS, size

| | Terms | CORS for `Origin: https://justmycode37.github.io` | z14 city tile wire / raw | Cache |
|---|---|---|---|---|
| swisstopo (Bern) | (current) | `*` | 223 kB gz / 489 kB | 1 h |
| OpenFreeMap | Free, "no limits on the number of map views or requests", commercial use allowed. ToS (24 Nov 2026): no automated collection except offline downloads (≤3000 tiles, ≤50 MB, ≤4 parallel requests, unique UA). As-is, "may discontinue at any time"; asks for donations | `*` | Berlin 206 kB, München 377 kB, Wien 437 kB gz / 380–736 kB raw (**poi = 61–66 %**: every `name:xx`) | 10 years, immutable versioned path |
| basemap.de | CC BY 4.0 (`data-sources.md` §7) | echoes origin + `Allow-Credentials` | 65–78 kB, **not gzipped** (48 kB if it were) | 23.5 h |
| basemap.at | CC BY 4.0 | `*` | 109 kB, not gzipped | 10 years |

OpenFreeMap city tiles are **1–2× swisstopo's on the wire and up to 1.5× in memory**, almost all of it POI name translations. Tiles answered empty by the protocol cost nothing.

## 6. Tilted map: heights and terrain

- **OpenFreeMap `building.render_height`/`render_min_height`** exist in Berlin, München, Wien and Innsbruck, in metres (Wien: many min-heights). This is enough for `fill-extrusion` and for `station-ghost`.
- **basemap.de LoD2** (`gdz_basemapde_3d_gebaeude/lod2_3857_null.json`, 15.6 kB, generator `pg2b3dm`) is **not standard 3D Tiles**. It uses a compact custom tree with `box` and `g`, 115 `red_external_N.json` children of about 200 kB each with ~5000 leaves `{b:[dx,dy,id]}`, a `transform` and a `global_transform`. Leaves are at `lod2_3857_null_data/tiles/<id>.b3dm`, which I found by trying paths; it isn't documented. The Berlin Mitte leaf `529056` is b3dm v1 → glTF 2, with no Draco or extensions, BATCH_LENGTH 906 (`gml_id`, `gebaeudefunktion`, `surface`), served **not gzipped**, CORS `*`. Heights are local Y-up metres: the vertices sit at 0–56 m after the +573.385 offset, so **relative to the ground, not absolute**. That means terrain must be added the way `buildings.ts` does for swissBUILDINGS3D. Germany only; Austria has nothing similar.
- **Mapterhorn** has full coverage. z12 Berlin (2200/1343) is 63 kB webp, 512 px, 19–78 m, mean 37 m. z12 Wien (2234/1420) is 63 kB, 153–245 m. z14 and z16 Berlin are also 200. Plausible values; no change needed besides the credit text (`terrain.ts:27`).

## Recommendation

**Design:** one style made of swisstopo plus OpenFreeMap.

- Order: OFM layers at the bottom (from Liberty, restyled), then a Swiss mask fill, then swisstopo's layers, then the app's layers.
- Two `addProtocol` handlers drop the requests that would only be thrown away. `swch://` returns an empty tile for tiles wholly outside a 1 km-buffered Swiss polygon. `ofm://` returns an empty tile for tiles wholly inside a 1 km inward-buffered polygon. Both fetch the real https URL, so the browser cache, the SW and `early.ts` prefetch still match.
- Keep swisstopo glyphs. Map OFM fonts to Frutiger Neue and use the sprite array `[default: swisstopo, ofm: OFM]`.

**Files to change:**

- `src/map-style.ts`: build the composite (merge Liberty layers, fonts, sprite prefix, mask, `within` on OFM symbols); add dark rules for Liberty ids.
- `src/tilejson.ts` and `src/inline/early.ts`: resolve the OFM TileJSON (versioned URL) next to swisstopo's.
- `src/sw/sw.ts`: add rules for `tiles.openfreemap.org` tiles, fonts and sprites.
- `src/app/live-vehicles.ts:81` and `lines-worker.ts`: choose the z14 tile URL per tile (swisstopo / OFM / both on the border). `vector-lines.ts` works unchanged on OFM.
- `xray.ts:106`, `station-ghost.ts:190`, `onboarding.ts:247`: take the source by position, not "the first layer".
- `platforms.ts:615`: outside Switzerland, match OFM `railway`/`bus` POIs to our stops by name and distance.
- `terrain.ts:27`: credit text. `tools/test_hosts.mts` and `docs/external-services.md`: add the new host.

**Prototype first:** at Basel/Lörrach and Konstanz/Kreuzlingen at z12–16, in light and dark, check:

- the mask seam;
- the count of OFM requests inside Switzerland (it should be 0 away from the border);
- tile memory against swisstopo in Bern.

**Risks:**

- OpenFreeMap is a donation-funded single operator that "may discontinue at any time". Keep the source swappable for a self-hosted Planetiler/OMT DACH extract, which could also strip the 60 % of `name:xx` POI bytes.
- OFM city tiles are up to 2× swisstopo's network bytes.
- OFM has no stop ids.
- basemap.de LoD2 needs a custom tileset reader and is Germany only. Use OFM `render_height` extrusions first.
