# Search, places and saved places (iOS)

The native port of the web app's place and address search, the place card and the places you keep. The spec is
`src/app/search*.ts`, `src/places.ts`, `src/opening-hours.ts`, `src/saved-places.ts`, `src/search-history.ts` and
`docs/search-history.md`; the Swift files are in `Santiago/Search/`.

## What is where

| File | What it does |
|---|---|
| `HomeSheet`, `SavedPlacesBar`, `CategoryChips`, `PlaceListView` | The sheet's root: field, saved places, recent/frequent, categories, typed results, a category's list |
| `PlaceSheet`, `PlaceDetails` | The place card (photo, open now, hours, phone, website, Directions, Start from here, Save, Departures) |
| `SearchStore` | The one `@Observable` store (environment): query, results, list, pins, dropped pin, saved places, history |
| `KanteSearch`, `SwisstopoSearch`, `PhotonSearch` | The three sources, as the web combines them |
| `SearchRank` | `combineResults()` and the "near you" pull of `search-rank.ts` |
| `PlaceEnrichment` | OpenStreetMap tags and Wikidata pictures for a place |
| `OpeningHours` | `opening_hours` reader: open now, the week's lines, Swiss public holidays |
| `SearchHistory`, `SavedPlaces` | What is kept on the device (UserDefaults), the rules of the web's modules |
| `Map/Layers/SearchPinsLayer`, `MapGestures` | The pins, and the long press that drops one |

## Other features can use

- `SearchStore.history` (`SearchHistory`) and `SearchStore.saved` (`SavedPlaces`): `history.clear()`, `history.count`,
  `saved.list`, `saved.rename(_:_:)`, `saved.remove(_:)` for Settings; `history.record(.trip(from:to:))` when a trip with two
  searched ends is planned. The history honours `settings.searchHistory`; saved places do not.
- `AppPlace.info` carries what a place knows under the keys of `PlaceInfo` (the engine's PoiInfo names, camel case, plus
  `address`, `osmID`, `searchKind`, `searchOrigin`).
- `SearchStore.plan(to:)` sets `app.to` and opens the journeys.

## Left out

- **Google Places** (web-only configuration): no ratings, price levels, reviews or Google photos. A card shows what OpenStreetMap,
  Wikidata and the engine know.
- **The web's own places tiles** (`map-places/`, toilets, recycling …): another feature's data (`PlacesMapLayer`). Their rows
  are not mixed into the search.
- **Platform rows** ("Bern Gleis 7"): the stop is found, the platform's own row needs `platforms.js`.
- **Add-on categories** other than the language courses chip, which opens the events.

## Tests

`SantiagoTests/OpeningHoursTests`, `SearchParsingTests`, `SearchRankTests`, `SearchHistoryTests`, `SearchBridgeTests` run the
web's own test cases (`tools/test_places.mts`, `test_search_rank.mts`, `test_search_history.mts`, `test_saved_places.mts`) on
the Swift port. They need no network.
