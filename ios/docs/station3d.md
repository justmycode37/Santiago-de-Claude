# 3D stations and train formation (iOS)

The native port of the web app's continuous 3D station view (`docs/station3d-solid.md`, `docs/train-formation.md`).
Code in `Santiago/Station3D/`.

## Opening it

```swift
// From a platform or a station: the traveller picks the walk's two ends in the card.
app.open(.station3D(stationID))                       // "st:Parentch:1:sloid:7000", "8507000" or "Bern"

// From a journey: the walk and the train come with it.
app.open(.station3DWalk(Station3DRequest(
    stationID: "st:Parentch:1:sloid:7000",
    from: .platform(uic: "8507000", ref: "7"),
    to: .platform(uic: "8507000", ref: "12"),       // or .entrance("Bahnhofplatz"), .coordinate(latitude:longitude:)
    train: Station3DTrain(role: .board, ride: CoachPlan.Ride(
        board: .init(uic: "8507000", ref: "12", sectors: "A-D"), alight: .init(uic: "8503000", ref: "31"),
        operatorName: "Schweizerische Bundesbahnen SBB", number: "1083", date: "2026-12-08"),
        line: "IC 8", headsign: "Romanshorn", departure: departureDate))))
```

The view needs the 3D stations add-on (`Addon.station3D`); `addons.offersStation3D(stationID)` checks both that and
the model, for entry points. `Station3DCatalog.hasModel(stationID:)` says whether a station has a model (the ten of `stations3d/index.js`:
Bern, Europaplatz, Wankdorf, Brünnen Westside, Bümpliz Nord, Zürich HB, Basel SBB, Luzern, Lausanne, Genève).

## Pieces

| File | Does |
|---|---|
| `Station3DCatalog.swift` | stop ids → model keys; `Station3DLoader` fetches `stations3d/<key>.js` and `<key>.solid.js` from the deployed web app and keeps them in `Caches/stations3d/` (refreshed after a week) |
| `StationScriptPayload.swift` | cuts the JSON value out of the web app's data scripts |
| `StationModel.swift`, `StationSolid.swift` | the model (walking graph, platforms, sectors) and its 3D companion |
| `StationRouter*.swift` | port of `src/station-route.ts`: endpoints, closures, the arc-based Dijkstra with the web's time model, step texts, sector times |
| `TrainFormation.swift`, `TrainLayout.swift`, `CoachPlan.swift`, `TrainCrowd.swift` | ports of `train-formation.ts`, `train-layout.ts`, `coach-plan.ts` (single ride), the occupancy forecast |
| `Scene/` | SceneKit: the building at true heights (×2.2 stretch), the way, the walker, the train hologram |
| `Station3DViewModel.swift`, `Station3DScreen.swift`, `CoachStripView.swift` | state and UI |

## Checked against the web

The router was compared with `src/station-route.ts` on 56 walks at Bern, Zürich HB, Brünnen and Wankdorf (28 pairs, with and
without step-free): same length, seconds, number of points and step texts. The train layout and door walks were compared for
a demo IC 2000 at Bern 4, 7, 12 and Zürich 8. `SantiagoTests/Station3DTests.swift` keeps the made-up station's
results (`Station3DFixture.swift`, made by `scripts/station3d-fixture.mjs`).

## Not ported

Trains in a row chosen together (`planChain`), indoor positioning (`indoornav.ts`: the puck is the device's GPS,
on the way's floor when near it), the cutaway hole and the dressed first-person interior (walls, ceilings, shop
fronts, lift car), trams and buses at their stops.
