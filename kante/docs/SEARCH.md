# Search (`Search`)

The engine's `Search` call (`q`, `near`, `limit`) searches one index (`kante-search`, built into `data/built/search.bin`)
for stations and stops, streets and house numbers, postcodes, and places from OpenStreetMap and swisstopo. A place
can be a town, a restaurant, a shop, a museum, a mountain or something similar. `near` ranks nearer results first among equal matches; `limit` is 1–30
(default 10). How matching and ranking work is described at the top of `engine/crates/search/src/lib.rs`.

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

## Addresses, postcodes and named places

Besides OpenStreetMap, the index reads three optional swisstopo inputs in `data/raw` (`scripts/fetch-data.sh`
fetches them; `engine/crates/search/src/official.rs` reads them). The build works without any of them.

| Input | File | Gives | GetMeta feature |
|---|---|---|---|
| Building address register | `register/adr.csv.zip` | Every Swiss building address: street, number, postcode, locality, municipality, canton | `search-register` |
| Directory of localities and postcodes | `localities/plz.csv.zip` | "3011", "3011 Bern", and villages OpenStreetMap has no place for | `search-names` (with swissNAMES3D) |
| swissNAMES3D | `names/swissnames3d.csv.zip` | Hamlets, quarters, peaks, passes, lakes, valleys, glaciers … | `search-names` |

- **Addresses**: the register's addresses join OpenStreetMap's. An OSM address with the same street and house
  number within 50 m of a register address is its twin and is left out, so a building with several entrances
  mapped counts once. OSM addresses without a twin stay: Liechtenstein's, and the few the register lacks.
- **Municipality and canton**: every address, street and place also answers to its municipality and canton ("Ittigen",
  "BE", "Bern"). These narrow a search but cost a little, so a result in the town of that name ranks first.
- **Postcodes**: one place per postcode and locality, listed as "Postcode" ("3011" → `3011` · Bern). A postcode
  shared by two localities gives two.
- **swissNAMES3D** names rank below OpenStreetMap's places, stops and addresses, so they fill gaps and never push
  those out of the top three. A name OpenStreetMap already has close by is not added again.
- **Typed words that find nothing**: when a query finds fewer than three results, words found nowhere and filler
  words ("in", "plz", "gemeinde", "adresse") are left out, then any one other word, then any two. Each of these steps
  ranks below the one before it.

The engine lists `search-register` and `search-names` in GetMeta's `features` only when it built its index with that
data, so an app can fall back to another geocoder until then.

## What a result carries

A `Place` in `SearchResponse.results` (kante/proto/kante/v1/engine.proto), in protobuf's text form:

```text
results {
  id: "poi:3299207088"  kind: PLACE_KIND_POI  name: "Cavallo Star"
  detail: "Restaurant · Bubenbergplatz 8, Bern"
  pos { lat_e7: 469475754 lon_e7: 74382717 }  dist_m: 149   # dist_m: with `near`
  icon: "restaurant"                                    # what to draw (below)
  category: "Restaurant"                                # places: the first part of `detail`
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
  }
}
```

`image` is a Wikimedia Commons file (`image=File:…`, `wikimedia_commons=File:…` or a Commons page URL), scaled to
400 px, or a direct `https` link to a `.jpg`/`.png`/`.webp`. Links to pages that only show a picture (Flickr,
Mapillary, a Commons category) are left out. The engine does not call Wikidata. The app looks up the
`wikidata` photo, or else the `brand_wikidata` (`brandWikidata` in TypeScript) logo, after it shows the list (`fillPhotos` in
`src/app/search-places.ts`).

### Icon keys

`station`, `address`, and for places (a postcode is `place`):

| Key | For |
|---|---|
| `restaurant`, `fast_food`, `cafe`, `bar`, `ice_cream`, `bakery` | food and drink |
| `grocery`, `mall`, `shop`, `hairdresser` | shops |
| `pharmacy`, `hospital`, `doctor`, `dentist` | health |
| `hotel`, `hut`, `camping` | places to stay |
| `museum`, `theatre`, `zoo`, `castle`, `sight`, `viewpoint` | culture and sights |
| `worship`, `school`, `library`, `civic`, `police`, `post`, `bank`, `office`, `info` | services |
| `parking`, `car`, `bike`, `taxi`, `airport` | getting around |
| `sport`, `swim`, `park` | sport and leisure |
| `city`, `village`, `mountain`, `water`, `nature` | towns and landscape |
| `place` | anything else |

New keys may be added; a client should draw an unknown key as `place`.

## Rebuilding

The index format is `search-v3`. Station hits name the timetable's stations by index, so the index belongs to
one timetable: `kante build` rebuilds `search.bin` whenever the timetable is built again, when the OSM extract or
one of the swisstopo inputs above changes, or when it finds an older format or one it did not write
(`built/manifest.json`, see `docs/ARCHITECTURE.md`). With the Swiss extract and all three inputs this takes about
12 s and 2.4 GB of memory, and `search.bin` is about 220 MB. The server does not use a `search.bin` built for
another timetable and answers from stations only until it is rebuilt.
