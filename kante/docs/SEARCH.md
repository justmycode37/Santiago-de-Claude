# Search (`Search`)

The engine's `Search` call (`q`, `near`, `limit`, `tags`, `within`, `radius_m`) searches one index (`kante-search`,
built into `data/built/search.bin`) for stations and stops, streets and house numbers, and places from
OpenStreetMap. A place can be a town, a restaurant, a shop, a museum, a mountain or something similar. `near` ranks
nearer results first among equal matches; `limit` is 1–30 (default 10). `within` keeps only results inside a box. How
matching and ranking work is described at the top of `engine/crates/search/src/lib.rs`. `Reverse` names what is at a
point (below).

## Finding places

- **By name**: "Einstein", "Migros", "Zytglogge". Alternative names, short names and names in other
  languages count too.
- **By kind**: "restaurant", "Apotheke", "Glace", "Baumarkt". Every category also answers to the words people
  type for it in German, French, Italian and English (`cats::keywords`).
- **By what it serves**: "pizza", "sushi", "thai", "kebab", "vegan". These come from the `cuisine` and `diet:*`
  tags, with the common cuisines also in other languages: "italienisch", "japanisch", "pizzeria"
  (`cats::cuisine_keywords`).
- Kind and cuisine words count only when typed (nearly) in full, so "pi" does not list every pizzeria. They
  combine with a town: "pizza zürich", "apotheke thun".
- A business that has a website, opening hours or a photo on OpenStreetMap ranks slightly above a bare name. A
  Wikidata link ranks it higher still. This stands in for ratings, which OpenStreetMap does not have.
- **By OpenStreetMap tag** (`tags`, engines whose `GetMeta.features` list `search-tags`): below.

## Places of a kind (`tags`)

`tags: ["amenity:pharmacy", "shop:chemist"]` lists the places with any of these tags (`key:value`, at most 24),
nearest to `near` first: within `radius_m` of it (default 1500 m, at most 25 km), or inside `within` when it is set.
`limit` is then 1–40. `q` is optional; when given, it keeps the places whose names (alternative names, the words
of their kind, an unnamed one's operator) have its words, as the app's filters do ("Gemeinde" among
`office:government`). Each result's `tag` is the tag it was found by, and `dist_m` its distance from `near`.

A place answers to the tag that made it its kind and to its other kinds: a hotel with `amenity=restaurant` also
answers to `amenity:restaurant`, and `cuisine`-like lists ("cafe;bakery") count as each value. The kinds are
OpenStreetMap's `place`, `aeroway`, `tourism`, `amenity`, `leisure`, `shop`, `healthcare`, `historic`, `office`,
`craft`, `man_made`, `natural` and others the index knows (`cats::classify`, `cats::kind_tags`; up to four tags a
place).

Some kinds are often unnamed and still what a traveller looks for. These are found by tag even without a name, and
never by a search for a name (`cats::utility`): `amenity:atm` ("Cash machine"), `amenity:toilets` ("Toilets"; not
those for customers only), `amenity:drinking_water`, `amenity:fountain`, `amenity:parking` (not spaces along a
street), `amenity:charging_station`, `amenity:bicycle_rental` and `amenity:fuel`, unless `access` is `private` or
`no`. An unnamed one is called by its kind, with its operator when mapped ("Cash machine (UBS)"); its `detail` is
its kind and town (with its address when mapped), the town being that of the nearest house. Benches, playgrounds
and post boxes without a name are not in the index.

## What a result carries

A `Place` in `SearchResponse.results` (kante/proto/kante/v1/engine.proto), in protobuf's text form:

```text
results {
  id: "poi:3299207088"  kind: PLACE_KIND_POI  name: "Cavallo Star"
  detail: "Restaurant · Bubenbergplatz 8, Bern"
  pos { lat_e7: 469475754 lon_e7: 74382717 }  dist_m: 149   # dist_m: with `near`
  icon: "restaurant"                                    # what to draw (below)
  category: "Restaurant"                                # places: the first part of `detail`
  prominence: 54                                        # places: how well known, 0…100 (below)
  tag: "amenity:restaurant"                             # places: the OpenStreetMap tag of its kind
  info {                                                # places: only what is mapped; absent when nothing is
    cuisine: "Italian, Pizza"
    diet: "Vegan options, Vegetarian options"
    opening_hours: "Mo-Sa 08:30-23:00; Su 10:00-22:00"  # OpenStreetMap's opening_hours, as mapped
    website: "https://www.cavallostar.ch/"
    phone: "+41 31 3117679"
    image: "https://commons.wikimedia.org/wiki/Special:FilePath/….jpg?width=400"
    wikidata: "Q246105"                                 # its photo is property P18 there, when `image` is missing
    brand_wikidata: "Q680727"                           # its brand's logo is property P154 there (Migros, Coop …)
    stars: "4"                                          # hotels
    wheelchair: "yes"                                   # OpenStreetMap's wheelchair: yes, limited or no
    logo: "https://commons.wikimedia.org/wiki/Special:FilePath/….svg?width=400"  # the brand's logo (Wikidata P154)
  }
}
```

`prominence` is ten times the score the app gave a category's places from OpenStreetMap's API and Wikidata (`enrich`
in `src/places.ts`), at most 100: 3 for a Wikidata item, 2 for a photo, 1.5 for a website, 1 for opening hours, 0.4
a hotel star and 0.1 a tag (at most 25), so a tenth of it ranks a list as that score did (`cats::prominence`).

`image` is a Wikimedia Commons file (`image=File:…`, `wikimedia_commons=File:…` or a Commons page URL), scaled to
400 px, or a direct `https` link to a `.jpg`/`.png`/`.webp`. Links to pages that only show a picture (Flickr,
Mapillary, a Commons category) are left out. When OpenStreetMap has no picture, `image` is the photo (P18) of the
place's `wikidata` item, and `logo` the logo (P154) of its `brand_wikidata` item, both from Wikidata as it was when
the index was built (`raw/wikidata/pictures.tsv`, below). The running engine never calls Wikidata. The app looks up
the `wikidata` photo, or else the `brand_wikidata` (`brandWikidata` in TypeScript) logo, for what is still missing
(`fillPhotos` in `src/app/search-places.ts`).

### Icon keys

`station`, `address`, and for places:

| Key | For |
|---|---|
| `restaurant`, `fast_food`, `cafe`, `bar`, `ice_cream`, `bakery` | food and drink |
| `grocery`, `mall`, `shop`, `hairdresser` | shops |
| `pharmacy`, `hospital`, `doctor`, `dentist` | health |
| `hotel`, `hut`, `camping` | places to stay |
| `museum`, `theatre`, `zoo`, `castle`, `sight`, `viewpoint` | culture and sights |
| `worship`, `school`, `library`, `civic`, `police`, `post`, `bank`, `office`, `info` | services |
| `toilets`, `drinking_water` | needs on the way |
| `parking`, `car`, `bike`, `taxi`, `airport` | getting around |
| `sport`, `swim`, `park` | sport and leisure |
| `city`, `village`, `mountain`, `water`, `nature` | towns and landscape |
| `place` | anything else |

New keys may be added; a client should draw an unknown key as `place`.

## Pin labels (`Reverse`)

`Reverse` names what is at a point: a named place within 30 m and no farther than the nearest house (one goes to
it: a shop, a museum, a station's kiosk; not a town, a hill, a road or a power line), else the nearest house within
60 m, else the nearest street within 150 m, else the nearest named place, towns and villages preferred. `dist_m` is
how far the answer is from the point, so that the app can say "Near …", and `tag` the kind of a place found. Engines
whose `GetMeta.features` list `reverse-poi` do the first step; an older index (below) starts at the house.

## Rebuilding

The index format is `search-v3`. Station hits name the timetable's stations by index, so the index belongs to
one timetable: `kante build` rebuilds `search.bin` whenever the timetable is built again, when the OSM extract
changes, or when it finds an older format or one it did not write (`built/manifest.json`, see
`docs/ARCHITECTURE.md`); a few seconds with the Swiss extract. The server does not use a `search.bin` built for
another timetable and answers from stations only until it is rebuilt. It still reads a `search-v2` index (built by
an engine from before `search-v3`), without the search by tag, `prominence`, `tag` and the pin's place, and then does
not list `search-tags` and `reverse-poi` in `GetMeta.features`.

The index reads one optional input besides the OSM extract: Wikidata's photos and logos,
`raw/wikidata/pictures.tsv` (`scripts/fetch-data.sh --wikidata`). `kante wikidata-wanted` lists the Wikidata items
the extract's places name (those without a photo, and every brand: 21 423 for the Swiss extract of December 2026),
and `scripts/wikidata-pictures.py` asks Wikidata for those not fetched yet or a month old, 50 at a time. Wikimedia
allows a client 10 requests a minute unless its User-Agent names a contact, so the script waits 6.5 s between
requests (about 50 minutes for all of them), or 1 s with `KANTE_WIKIDATA_UA` set to a User-Agent with a contact. A
deploy fetches for up to 10 minutes when the file is missing (`deploy/deploy.sh`), the Monday refresh for up to 30
(`deploy/refresh-data.sh`), each going on where the last stopped, and a change to the file rebuilds the index.
Without it the index is built as before, with OpenStreetMap's photos only.
