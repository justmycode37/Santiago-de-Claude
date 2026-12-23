# The map

`Map/` is the only place that touches `MKMapView`. Everything else talks to `app.map` (`MapModel`) and draws through a
`MapLayer`.

| File | What it is |
|---|---|
| `MapModel.swift` | What the map shows, how to move it, who hears of it. `app.map` |
| `MapLayer.swift` | The protocol for features, `MapSurface` (their part of the map), `MapTheme` |
| `MapMarker.swift` | Things at a point: `MapMarker`, `MapIcon`, `MapNameStyle` |
| `MapShape.swift` | Lines, areas, circles and tiles on the ground |
| `MapDraw.swift` | The app's own pins, boards and signs as `MapIcon`s |
| `MapHost.swift` | The view itself: gestures, camera, diffing, names |
| `Model/` | Pure and tested: `MapZoom`, `ZoomCurve`, `GeoBox`, `MapFit`, `MapBand`, `MapTapPicker`, `MapLabelLayout`, `JourneyMapParts` |
| `StopStore.swift` | The stops of the timetable, `app.stops` |
| `Layers/` | Stops and platforms, the journey, places and events, live vehicles, search pins |

## What the map shows

Updated when the map has come to rest, and observable:

```swift
app.map.center          // the middle of the free part (between the top of the screen and the sheet)
app.map.region          // the free part; nil before the map was first drawn
app.map.visibleBounds   // the whole screen, also what lies under the sheet: load for this
app.map.zoom            // the web app's zoom (MapLibre, 512-point tiles): use its thresholds as they are
app.map.heading, .pitch, .is3D, .distance
```

`MapZoom` converts between zoom, metres per point and MapKit's camera distance.

A camera that is moving is told frame by frame, for what has to be drawn every frame. Only cheap work:

```swift
app.map.onCameraMove(self) { frame in … }   // center, zoom, heading, pitch, metresPerPoint
```

Listeners are kept weakly by their owner (`self`): no need to remove them. One owner has one listener of each kind.

## Moving it

```swift
app.map.show(coordinate, zoom: 16)
app.map.fit(coordinates, maxZoom: 17)          // north up, in the free part
app.map.setCamera(center: c, zoom: 17, heading: 90, pitch: 45, duration: 0.8)   // nil keeps what it is
app.map.setCamera(center: c, distance: 380, duration: 1, curve: .linear)        // following, once a second
app.map.follow = .location                     // .none, .location, .heading
```

- Nothing has to allow for the sheet: `insets` (set by `MapScreen` from `app.sheetHeight`) are the map's layout margins, so
  the middle, `fit` and Apple's legal label keep clear of it and move up with it.
- Before the map has a size, moves are kept and made then.
- Any move ends `follow`. A pan by the traveller ends it too.
- With Reduce Motion, moves are made at once (a camera that follows still glides: it moves no more than you do).

A camera that follows something has the map for itself, until anything else moves it: the traveller's finger, the locate and
3D buttons, another follower, a search that shows its places. Then it stops:

```swift
app.map.takeCamera(self, losesTo: [.pan]) { [weak self] in self?.following = false }   // a pinch keeps following, nearer
app.map.setCamera(center: c, distance: 380, duration: 1, curve: .linear, by: self)     // once a second; nothing without the camera
app.map.releaseCamera(self)                                                            // when it stops by itself
```

`onUserGesture(self) { gesture in … }` tells of every gesture (`.pan .zoom .rotate .pitch`).

Touches: `onLongPress`, `onEmptyTap`, and `pickPoint`, which while set gets every tap ("Pick a spot on the map").

## A layer

```swift
final class CinemaLayer: MapLayer {
    private let store: CinemaStore
    init(store: CinemaStore) { self.store = store }

    func attach(to surface: MapSurface) {
        surface.observe { [weak self, weak surface] in       // again whenever something it read changes
            guard let self, let surface else { return }
            surface.setMarkers(store.shown.map { c in
                var m = MapMarker(id: c.id, coordinate: c.coordinate,
                                  icon: .place(symbol: "popcorn.fill", fill: UIColor(Palette.rose), ink: .white, key: "rose"))
                m.name = c.name
                m.band = .places
                m.rank = .place                              // without a rank it cannot be tapped
                m.selected = c.id == store.openID
                return m
            })
        }
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) { store.open(id) }
}
```

Added once in `MapScreen.addLayers()`: `app.map.add(CinemaLayer(store: cinema))`. `app.map.remove(layer)` takes it off
with all it drew.

- **`setMarkers` and `setShapes` take the whole list**; the map finds what changed by `id`. Give things stable ids.
- `setMarkers(…, moving: 1)` lets markers glide to their new places for a second.
- `cameraSettled(_:)` is the place to choose what to draw for `viewport.bounds` and `viewport.zoom`. Hold back what is out
  of view: a few hundred markers are fine, thousands are not.
- `themeChanged(_:)`: icons are drawn again by themselves. Only a layer that draws in its own way needs it.
- `moveMarkers(["friend": here], moving: 1)` moves markers and does nothing else (no diffing, no new names): for what moves
  many times a second.
- `zooms` of a marker or shape (`ZoomSpan(from: 14, to: 17)`, as the web's `minzoom` and `maxzoom`): it fades in and out at
  those while the map is moved, without the layer choosing again. A tile overlay needs its own `minimumZ` too, else
  MapKit loads what is not seen.
- What makes room for a layer that shows something to look at (a journey, a hike, a piste map):
  `surface.setQuiet(true)` greys Apple's map, `surface.setStops(.edges)` leaves of the stops only the numbered platforms from
  near, `.none` nothing; `nil` takes it back. It ends by itself with the layer. `app.map.shownStops` says what is left.

### Icons and names

A `MapIcon` is a picture drawn once per `key`, size and theme, and shared. **The key must name everything the drawing
depends on.** Markers are never SwiftUI views.

A `name` is written beside the icon only where it covers no icon and no more important name (`importance`: smaller goes
first; a lower band goes after a higher one). `nameStyle.sides` says where it may go, the best place first. The name of the
`selected` marker is always shown.

### Shapes

```swift
MapShape(id: "slope", geometry: .line(points), stroke: .systemBlue, width: ZoomCurve([(10, 2), (17, 6)]), band: .lines)
MapShape(id: "reach", geometry: .area(outline, holes: []), fill: UIColor(Palette.navy).withAlphaComponent(0.2), band: .areas)
MapShape(id: "hiking", geometry: .tiles(overlay), alpha: 0.7, band: .base)
```

A line with an outline is two shapes, the outline with the lower `order`. `dash` is in line widths, as the web's
`line-dasharray`. `trim: 0.3...1` draws only that part of a `.line` (in shares of its length on the map: `JourneyMapParts.share(of:atKm:)`
works it out from kilometres): the way behind you and the way ahead are two shapes of one line, and as you go only their `trim`
changes. A dynamic `UIColor` follows light and dark.

### What lies on top

`MapBand`, lowest first: base, areas, lines, journey, stops, places, vehicles, pins, user. `order` sorts within a band.
Shapes always lie under markers: that is MapKit's.

### Taps

One recognizer for the whole map. What is under the finger goes first, by `MapTapRank` (vehicle, pin, place, stop, line);
else the nearest within 22 points, so a small thing on its own has a reach of 44. An area is meant only where nothing else
is that near. Of two alike the upper one, then the one whose middle is nearer. A layer that draws without markers answers
`hits(at:)`.

## Stops

Every stop of the timetable with its platforms, bays and piers comes with the app (`Resources/Data/Stops/platforms.bin`,
made by `scripts/build-platforms.sh` from the web app's data) and is read once, off the main actor.

- `StopsMapLayer`: large stations from zoom 9, every station from 12, boats and cable cars from 13, trams and buses from
  14; signs with names from 15.5, each edge with its number from 17 (`StopIndex`). Where signs would lie on each other the
  more important one stays. While a journey is shown only the edges are
  (`setStops(.edges)`): its own stops have the names.
- A tap on a stop opens its departures, on an edge that edge's (`stop.place(edge:)` → `app.open(.departures(…))`).
- `await app.stops?.nearestStops(to: here, count: 5)`: within a kilometre, by their nearest edge.
- More (an edge's level, bearing, sectors, stops in a box): `await PlatformStore.shared.pack()`, see `PlatformPack.swift`.

## Look

Apple's map with realistic elevation (`MKStandardMapConfiguration`), or its satellite pictures with names
(`MKHybridMapConfiguration`); the choice is kept, as the web app's `mapView`. Of Apple's places only those are shown that
say where you are: parks, castles, museums, stadiums, hospitals, airports … No stops (ours are better), shops or
restaurants (the Places add-on's groups).

What the web app draws by itself for 3D (`docs/map-terrain.md`), MapKit brings:

| Web | Here |
|---|---|
| Terrain from height tiles | MapKit's elevation, on both looks |
| Buildings raised from OpenStreetMap | MapKit's buildings, with detailed landmarks |
| Bridges and viaducts lifted off the ground | MapKit's, where Apple has modelled them |
| Tilt with two fingers, 3D switch | The same two fingers, and the 3D button |

Not here:

- **The journey through tunnels** (dashed line, portals of ride tunnels): the web reads the rails' tunnels from its vector
  tiles. MapKit does not give its map data away, and the engine's way does not say where it is below ground. A ride is
  drawn in one style from end to end. A *walk* below ground is dashed with its portals, as on the web: the engine knows
  its levels.
- **Lines shifted by depth when tilted**: MapKit's overlays lie on the ground.
- **The washed-out map behind a journey** is MapKit's muted map instead, at every zoom; on satellite pictures there is none.

## Your location

MapKit's blue dot, with a cone for the way the phone points. The locate button goes through off, in the middle, and turned
the way you face, as on Apple Maps. The compass is there while the map is turned; a tap puts north up.

## Pictures

`scripts/dev.sh shot <scene> out.png`: `map-bern`, `map-satellite`, `map-3d`, `map-zurich-stops`, each with a place of your choice:
`map-bern:47.378,8.540,16,60,30` (latitude, longitude, zoom, pitch, heading).
